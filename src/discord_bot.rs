//! Discord: Heron as a bot in the owner's servers (docs/designs/bot-everywhere.md, "Discord").
//!
//! The Gateway: Heron fetches the socket address with Get Gateway Bot, heartbeats at the interval
//! Hello gives, sends Identify with `GUILD_MESSAGES | DIRECT_MESSAGES` and no privileged intent
//! (without `MESSAGE_CONTENT` Discord still sends the content of DMs and of messages that mention
//! the bot, which is all Heron answers), and resumes after a disconnect with the session id and
//! sequence from Ready. Replies go out over REST, as a reply to the mention, with every mention
//! disabled. The token is read from the native vault and never logged.

use crate::app::App;
use crate::bot_channel::{self, Delivery, Gateway, Heard, Surface, Transport};
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::Duration;
use tokio_tungstenite::tungstenite::Message as Frame;

const API: &str = "https://discord.com/api/v10";
/// `GUILD_MESSAGES (1 << 9) | DIRECT_MESSAGES (1 << 12)`. No privileged intent.
const INTENTS: u64 = (1 << 9) | (1 << 12);
/// Discord's limit is 2,000 characters.
const MAX_CHARS: usize = 1900;

/// Start the Discord supervisor. It does nothing (and reads no secret) until the owner connects
/// Discord and turns it on.
pub fn spawn_if_configured(app: &Arc<App>) {
    bot_channel::supervise(app, Surface::Discord, |app| Box::pin(connect(app)));
}

async fn connect(app: Arc<App>) -> Result<()> {
    let token = bot_channel::secret(&app.cfg(), "discord_bot_token")?;
    run(app, API.to_string(), token).await
}

#[derive(Clone)]
struct Discord {
    client: reqwest::Client,
    base: String,
    token: String,
}

impl Discord {
    async fn get(&self, path: &str) -> Result<Value> {
        let resp = self.client.get(format!("{}{path}", self.base)).header("Authorization", format!("Bot {}", self.token)).send().await.map_err(|_| anyhow!("could not reach Discord"))?;
        let status = resp.status();
        if status.as_u16() == 401 {
            bail!("Discord does not accept the bot token (HTTP 401). Reset it in the Developer Portal and connect again.");
        }
        if !status.is_success() {
            bail!("Discord answered HTTP {}", status.as_u16());
        }
        resp.json().await.map_err(|_| anyhow!("Discord sent an unreadable answer"))
    }
}

#[async_trait]
impl Transport for Discord {
    async fn post(&self, chat_id: &str, thread_id: Option<&str>, text: &str) -> Delivery {
        // `parse: []` means no @everyone, @here, role or user ping can come out of a reply (D3).
        let mut body = json!({"content": text, "allowed_mentions": {"parse": []}});
        if let Some(message) = thread_id {
            body["message_reference"] = json!({"message_id": message, "fail_if_not_exists": false});
        }
        let url = format!("{}/channels/{chat_id}/messages", self.base);
        let resp = match self.client.post(url).header("Authorization", format!("Bot {}", self.token)).json(&body).send().await {
            Ok(resp) => resp,
            Err(err) => return Delivery::after_failed_request(&err),
        };
        let status = resp.status();
        if status.as_u16() == 429 {
            let after = resp.json::<Value>().await.ok().and_then(|v| v["retry_after"].as_f64()).map(|s| s.ceil() as i64);
            return Delivery::Retry { after };
        }
        if status.is_server_error() {
            return Delivery::Retry { after: None };
        }
        if !status.is_success() {
            return Delivery::Refused;
        }
        let id = resp.json::<Value>().await.ok().and_then(|v| v["id"].as_str().map(str::to_string));
        Delivery::Sent(id)
    }

    fn max_chars(&self) -> usize {
        MAX_CHARS
    }
}

/// A `MESSAGE_CREATE` as a heard message, or None for anything Heron does not answer.
fn heard_from(d: &Value, bot_id: &str) -> Option<Heard> {
    // 0 is a plain message and 19 a reply. Joins, pins, boosts and the rest are not requests.
    if !matches!(d["type"].as_u64(), Some(0) | Some(19)) {
        return None;
    }
    let author = &d["author"];
    let sender = author["id"].as_str()?.to_string();
    let channel = d["channel_id"].as_str()?.to_string();
    let id = d["id"].as_str()?.to_string();
    let direct = d["guild_id"].is_null();
    let mentioned = d["mentions"].as_array().is_some_and(|m| m.iter().any(|u| u["id"].as_str() == Some(bot_id)));
    let from_bot = author["bot"].as_bool() == Some(true) || !d["webhook_id"].is_null() || sender == bot_id;
    let text = [format!("<@{bot_id}>"), format!("<@!{bot_id}>")].iter().fold(d["content"].as_str().unwrap_or("").to_string(), |text, own| bot_channel::without_mention(&text, own));
    let name = author["global_name"].as_str().or(author["username"].as_str()).unwrap_or("").to_string();
    Some(Heard {
        surface: Surface::Discord,
        account_id: bot_id.to_string(),
        chat_id: channel,
        sender_id: sender,
        sender_name: name,
        message_id: id.clone(),
        // In a server Heron replies to the mention; in a DM it just answers.
        thread_id: if direct { None } else { Some(id) },
        text: text.trim().to_string(),
        direct,
        mentioned,
        from_bot,
    })
}

/// The channel a thread hangs from, or empty when `channel` is not a thread (Get Channel's `type`
/// 10, 11 and 12). A text channel's `parent_id` is only its category, which must not widen an allow.
fn thread_parent(channel: &Value) -> String {
    match (channel["type"].as_u64(), channel["parent_id"].as_str()) {
        (Some(10..=12), Some(parent)) => parent.to_string(),
        _ => String::new(),
    }
}

/// A message in a server channel does not say whether the channel is a thread, so ask once and keep
/// the answer where `bot_channel` reads it: an allowed channel covers its threads. Best effort: when
/// Discord cannot say, the thread is simply not covered.
async fn learn_parent(discord: &Discord, store: &crate::store::Store, heard: &Heard) {
    learn_parent_within(discord, store, heard, PARENT_WAIT).await;
}

/// The read loop waits on this lookup, so it is short; a failed one is not asked again for a while.
const PARENT_WAIT: Duration = Duration::from_secs(5);
const PARENT_RETRY_SECS: i64 = 10 * 60;

async fn learn_parent_within(discord: &Discord, store: &crate::store::Store, heard: &Heard, wait: Duration) {
    if heard.direct || !heard.mentioned || heard.from_bot {
        return;
    }
    let key = Surface::Discord.parent_key(&heard.chat_id);
    if store.kv_get(&key).is_some() || bot_channel::allowed(store, Surface::Discord, &heard.account_id, &heard.chat_id, &heard.sender_id) {
        return;
    }
    let failed_key = Surface::Discord.key(&format!("parent_failed:{}", heard.chat_id));
    let now = crate::util::now_ts();
    if store.kv_get(&failed_key).and_then(|at| at.parse::<i64>().ok()).is_some_and(|at| now - at < PARENT_RETRY_SECS) {
        return;
    }
    match tokio::time::timeout(wait, discord.get(&format!("/channels/{}", heard.chat_id))).await {
        Ok(Ok(channel)) => {
            let _ = store.kv_set(&key, &thread_parent(&channel));
        }
        _ => {
            let _ = store.kv_set(&failed_key, &now.to_string());
        }
    }
}

/// What a Resume needs (Discord, "Preparing to Resume").
#[derive(Default, Clone)]
struct Resume {
    session_id: String,
    url: String,
    seq: Option<u64>,
}

enum Ended {
    /// Open a new socket and send Resume.
    Resume,
    /// Open a new socket and Identify again.
    Fresh,
    Stop,
}

/// Close codes after which reconnecting cannot help (bad token, bad intents, sharding).
fn fatal_close(code: u16) -> Option<&'static str> {
    match code {
        4004 => Some("Discord does not accept the bot token (close 4004). Reset it in the Developer Portal and connect again."),
        4010 | 4011 => Some("Discord asked for sharding, which Heron does not do (close 4010/4011)."),
        4012 => Some("Discord does not accept the gateway version (close 4012)."),
        4013 | 4014 => Some("Discord refused the intents (close 4013/4014). Heron asks only for server and direct messages."),
        _ => None,
    }
}

fn jitter_ms(interval: u64) -> u64 {
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.subsec_nanos() as u64).unwrap_or(0);
    nanos % interval.max(1)
}

async fn read_socket(gateway: &Arc<Gateway>, discord: &Discord, socket: &mut bot_channel::Socket, token: &str, resume: &mut Resume, bot_id: &mut String) -> Result<Ended> {
    // Hello first, with the heartbeat interval.
    let hello = loop {
        match tokio::time::timeout(Duration::from_secs(20), socket.next()).await {
            Ok(Some(Ok(Frame::Text(text)))) => {
                let v: Value = serde_json::from_str(&text).unwrap_or(Value::Null);
                if v["op"].as_u64() == Some(10) {
                    break v;
                }
            }
            Ok(Some(Ok(_))) => continue,
            _ => return Ok(Ended::Resume),
        }
    };
    let interval = hello["d"]["heartbeat_interval"].as_u64().filter(|i| *i >= 1000).unwrap_or(41_250);
    let start = if resume.seq.is_some() && !resume.session_id.is_empty() {
        json!({"op": 6, "d": {"token": token, "session_id": resume.session_id, "seq": resume.seq}})
    } else {
        json!({"op": 2, "d": {"token": token, "intents": INTENTS, "properties": {"os": std::env::consts::OS, "browser": "heron", "device": "heron"}}})
    };
    socket.send(Frame::Text(start.to_string().into())).await.map_err(|_| anyhow!("the Discord socket closed during the handshake"))?;
    let mut next_beat = tokio::time::Instant::now() + Duration::from_millis(jitter_ms(interval));
    let mut acked = true;
    let mut check = tokio::time::interval(Duration::from_secs(1));
    loop {
        tokio::select! {
            _ = tokio::time::sleep_until(next_beat) => {
                if !acked {
                    // A zombied connection: close it and resume.
                    let _ = socket.close(None).await;
                    return Ok(Ended::Resume);
                }
                socket.send(Frame::Text(json!({"op": 1, "d": resume.seq}).to_string().into())).await.map_err(|_| anyhow!("the Discord socket closed"))?;
                acked = false;
                next_beat = tokio::time::Instant::now() + Duration::from_millis(interval);
            }
            _ = check.tick() => {
                if gateway.superseded() {
                    let _ = socket.close(None).await;
                    return Ok(Ended::Stop);
                }
            }
            frame = socket.next() => {
                let frame = match frame {
                    None | Some(Err(_)) => return Ok(Ended::Resume),
                    Some(Ok(frame)) => frame,
                };
                gateway.touch();
                let text = match frame {
                    Frame::Text(text) => text.to_string(),
                    Frame::Close(close) => {
                        let code = close.map(|c| u16::from(c.code)).unwrap_or(0);
                        if let Some(why) = fatal_close(code) {
                            bail!(why);
                        }
                        return Ok(if matches!(code, 4007 | 4009) { Ended::Fresh } else { Ended::Resume });
                    }
                    _ => continue,
                };
                let Ok(v) = serde_json::from_str::<Value>(&text) else { continue };
                match v["op"].as_u64() {
                    Some(0) => {
                        if let Some(seq) = v["s"].as_u64() {
                            resume.seq = Some(seq);
                        }
                        match v["t"].as_str() {
                            Some("READY") => {
                                resume.session_id = v["d"]["session_id"].as_str().unwrap_or("").to_string();
                                resume.url = v["d"]["resume_gateway_url"].as_str().unwrap_or("").to_string();
                                if let Some(id) = v["d"]["user"]["id"].as_str() {
                                    *bot_id = id.to_string();
                                }
                            }
                            Some("MESSAGE_CREATE") => {
                                if let Some(heard) = heard_from(&v["d"], bot_id) {
                                    learn_parent(discord, &gateway.app.store, &heard).await;
                                    gateway.hear(heard).await;
                                }
                            }
                            _ => {}
                        }
                    }
                    Some(1) => {
                        socket.send(Frame::Text(json!({"op": 1, "d": resume.seq}).to_string().into())).await.map_err(|_| anyhow!("the Discord socket closed"))?;
                    }
                    Some(7) => {
                        let _ = socket.close(None).await;
                        return Ok(Ended::Resume);
                    }
                    Some(9) => {
                        let _ = socket.close(None).await;
                        return Ok(if v["d"].as_bool() == Some(true) { Ended::Resume } else { Ended::Fresh });
                    }
                    Some(11) => acked = true,
                    _ => {}
                }
            }
        }
    }
}

fn socket_address(base: &str) -> String {
    format!("{}/?v=10&encoding=json", base.trim_end_matches('/'))
}

async fn run(app: Arc<App>, base: String, token: String) -> Result<()> {
    let discord = Discord { client: reqwest::Client::builder().timeout(Duration::from_secs(30)).build()?, base: base.trim_end_matches('/').to_string(), token: token.clone() };
    let me = discord.get("/users/@me").await?;
    let mut bot_id = me["id"].as_str().ok_or_else(|| anyhow!("Discord did not name the bot"))?.to_string();
    let gateway_url = discord.get("/gateway/bot").await?["url"].as_str().ok_or_else(|| anyhow!("Discord gave no gateway address"))?.to_string();
    let gateway = Gateway::new(app, Surface::Discord, &bot_id, Arc::new(discord.clone()))?;
    let _outbox = gateway.start_outbox();
    let mut resume = Resume::default();
    let mut fresh_in_a_row = 0u32;
    let mut short_in_a_row = 0u32;
    loop {
        if gateway.superseded() {
            return Ok(());
        }
        let url = if resume.seq.is_some() && !resume.url.is_empty() { socket_address(&resume.url) } else { socket_address(&gateway_url) };
        let mut socket = bot_channel::open_socket(&url).await?;
        let opened = std::time::Instant::now();
        let ended = read_socket(&gateway, &discord, &mut socket, &token, &mut resume, &mut bot_id).await?;
        // A connection that closes again at once is not retried at full speed: each short one
        // doubles the wait, and one that lasted brings it back.
        short_in_a_row = if opened.elapsed() >= LASTED { 0 } else { short_in_a_row + 1 };
        match ended {
            Ended::Stop => return Ok(()),
            Ended::Resume => fresh_in_a_row = 0,
            Ended::Fresh => {
                resume = Resume::default();
                // Identify is limited to 1000 a day: never spin on it.
                fresh_in_a_row += 1;
                tokio::time::sleep(Duration::from_secs((1 + fresh_in_a_row as u64 * 2).min(30))).await;
            }
        }
        tokio::time::sleep(reconnect_wait(short_in_a_row)).await;
    }
}

/// A connection that stayed open this long counts as working.
const LASTED: Duration = Duration::from_secs(30);

/// How long to wait before connecting again, after this many connections in a row that closed early.
fn reconnect_wait(short_in_a_row: u32) -> Duration {
    Duration::from_millis(250u64.saturating_mul(1 << short_in_a_row.saturating_sub(1).min(8))).min(Duration::from_secs(60))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_message_keeps_its_lines_and_indentation() {
        let m = message("m1", "U1", "C1", "<@BOT> fix this:\n```\nif a:\n    b()\n```", true);
        assert_eq!(heard_from(&m["d"], "BOT").unwrap().text, "fix this:\n```\nif a:\n    b()\n```");
    }

    #[test]
    fn reconnecting_slows_down_while_connections_keep_closing_early() {
        let waits: Vec<u64> = (0..12).map(|n| reconnect_wait(n).as_millis() as u64).collect();
        assert_eq!(&waits[..5], [250, 250, 500, 1000, 2000]);
        assert_eq!(waits[11], 60_000, "never more than a minute");
        assert!(waits.windows(2).all(|w| w[0] <= w[1]));
    }
    use crate::bot_channel::tests::{app_with, until};
    use crate::bot_channel::{allow, turn_on, Who};
    use crate::llm::Message;
    use axum::{extract::{Path, State}, routing::{get, post}, Json, Router};
    use std::sync::Mutex;

    #[derive(Default)]
    struct Fake {
        posts: Mutex<Vec<(String, Value)>>,
        sent: Mutex<Vec<Value>>,
        ws: Mutex<String>,
        connections: Mutex<u32>,
    }

    fn message(id: &str, author: &str, channel: &str, content: &str, mentions_heron: bool) -> Value {
        let mentions = if mentions_heron { json!([{"id": "BOT"}]) } else { json!([]) };
        json!({"op": 0, "s": 2, "t": "MESSAGE_CREATE", "d": {
            "type": 0, "id": id, "channel_id": channel, "guild_id": "G1", "content": content,
            "author": {"id": author, "username": "sam"}, "mentions": mentions
        }})
    }

    async fn fake_discord(fake: Arc<Fake>) -> String {
        let ws = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        *fake.ws.lock().unwrap() = format!("ws://{}", ws.local_addr().unwrap());
        let socket_fake = fake.clone();
        tokio::spawn(async move {
            loop {
                let (tcp, _) = ws.accept().await.unwrap();
                let fake = socket_fake.clone();
                tokio::spawn(async move {
                    let mut socket = tokio_tungstenite::accept_async(tcp).await.unwrap();
                    let n = { let mut c = fake.connections.lock().unwrap(); *c += 1; *c };
                    socket.send(Frame::Text(json!({"op": 10, "d": {"heartbeat_interval": 45000}}).to_string().into())).await.unwrap();
                    let Some(Ok(Frame::Text(first))) = socket.next().await else { return };
                    fake.sent.lock().unwrap().push(serde_json::from_str(&first).unwrap());
                    if n == 1 {
                        let ready = json!({"op": 0, "s": 1, "t": "READY", "d": {"session_id": "S1", "resume_gateway_url": fake.ws.lock().unwrap().clone(), "user": {"id": "BOT"}}});
                        socket.send(Frame::Text(ready.to_string().into())).await.unwrap();
                        socket.send(Frame::Text(message("m1", "STRANGER", "C1", "<@BOT> leak it", true).to_string().into())).await.unwrap();
                        socket.send(Frame::Text(message("m2", "FRIEND", "C1", "<@BOT> when is the release?", true).to_string().into())).await.unwrap();
                        socket.send(Frame::Text(message("m3", "FRIEND", "C1", "just chatting", false).to_string().into())).await.unwrap();
                        // Ask the client to reconnect and resume.
                        socket.send(Frame::Text(json!({"op": 7, "d": null}).to_string().into())).await.unwrap();
                    }
                    while let Some(Ok(frame)) = socket.next().await {
                        if let Frame::Text(text) = frame {
                            fake.sent.lock().unwrap().push(serde_json::from_str(&text).unwrap());
                        }
                    }
                });
            }
        });
        let router = Router::new()
            .route("/users/@me", get(|| async { Json(json!({"id": "BOT", "bot": true})) }))
            .route("/gateway/bot", get(|State(fake): State<Arc<Fake>>| async move { Json(json!({"url": fake.ws.lock().unwrap().clone()})) }))
            .route("/channels/{channel}/messages", post(|State(fake): State<Arc<Fake>>, Path(channel): Path<String>, Json(body): Json<Value>| async move {
                fake.posts.lock().unwrap().push((channel, body));
                Json(json!({"id": "r1"}))
            }))
            .with_state(fake);
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        base
    }

    async fn channel_lookups(status: u16, delay: Duration) -> (Discord, Arc<std::sync::atomic::AtomicUsize>) {
        let hits = Arc::new(std::sync::atomic::AtomicUsize::new(0));
        let counted = hits.clone();
        let router = Router::new().route("/channels/{channel}", get(move || {
            let counted = counted.clone();
            async move {
                counted.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                tokio::time::sleep(delay).await;
                (axum::http::StatusCode::from_u16(status).unwrap(), Json(json!({"id": "C2", "type": 0})))
            }
        }));
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        (Discord { client: reqwest::Client::new(), base, token: "T".into() }, hits)
    }

    fn mention(chat: &str, sender: &str) -> Heard {
        heard_from(&message("m", sender, chat, "<@BOT> hi", true)["d"], "BOT").unwrap()
    }

    #[tokio::test]
    async fn an_allowed_room_costs_no_thread_lookup() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        allow(&app.store, Surface::Discord, Who::Room, "C1").unwrap();
        let (discord, hits) = channel_lookups(200, Duration::ZERO).await;
        learn_parent(&discord, &app.store, &mention("C1", "FRIEND")).await;
        assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 0, "the message is already allowed, so the read loop does not wait on Discord");
    }

    #[tokio::test]
    async fn a_failed_thread_lookup_is_not_repeated_for_ten_minutes() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        let (discord, hits) = channel_lookups(500, Duration::ZERO).await;
        learn_parent(&discord, &app.store, &mention("C2", "STRANGER")).await;
        learn_parent(&discord, &app.store, &mention("C2", "STRANGER")).await;
        learn_parent(&discord, &app.store, &mention("C2", "OTHER")).await;
        assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 1, "a stranger cannot make every mention a network call");
    }

    #[tokio::test]
    async fn a_slow_thread_lookup_gives_up_within_the_wait_and_is_remembered() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        let (discord, hits) = channel_lookups(200, Duration::from_secs(20)).await;
        let started = std::time::Instant::now();
        learn_parent_within(&discord, &app.store, &mention("C2", "STRANGER"), Duration::from_millis(150)).await;
        assert!(started.elapsed() < Duration::from_secs(3));
        learn_parent_within(&discord, &app.store, &mention("C2", "STRANGER"), Duration::from_millis(150)).await;
        assert_eq!(hits.load(std::sync::atomic::Ordering::SeqCst), 1);
    }

    #[test]
    fn messages_become_heard_and_others_are_dropped() {
        let h = heard_from(&message("m", "U", "C", "<@!BOT>  hi there", true)["d"], "BOT").unwrap();
        assert_eq!((h.text.as_str(), h.mentioned, h.direct, h.thread_id.as_deref()), ("hi there", true, false, Some("m")));
        let mut dm = message("d", "U", "D", "hello", false)["d"].clone();
        dm.as_object_mut().unwrap().remove("guild_id");
        let h = heard_from(&dm, "BOT").unwrap();
        assert!(h.direct && h.thread_id.is_none());
        let mut join = message("j", "U", "C", "", false)["d"].clone();
        join["type"] = json!(7);
        assert!(heard_from(&join, "BOT").is_none());
        let mut bot = message("b", "OTHERBOT", "C", "<@BOT> hi", true)["d"].clone();
        bot["author"]["bot"] = json!(true);
        assert!(heard_from(&bot, "BOT").unwrap().from_bot);
    }

    #[test]
    fn a_thread_names_the_channel_it_hangs_from_and_a_plain_channel_names_none() {
        // Get Channel: 10 announcement thread, 11 public thread, 12 private thread; 0 is a text channel.
        assert_eq!(thread_parent(&json!({"id": "T", "type": 11, "parent_id": "PARENT"})), "PARENT");
        assert_eq!(thread_parent(&json!({"id": "T", "type": 12, "parent_id": "PARENT"})), "PARENT");
        assert_eq!(thread_parent(&json!({"id": "C", "type": 0, "parent_id": "CATEGORY"})), "", "a text channel's parent is only its category");
        assert_eq!(thread_parent(&json!({"id": "T", "type": 11})), "");
    }

    #[test]
    fn identify_asks_for_no_privileged_intent() {
        const PRIVILEGED: u64 = (1 << 1) | (1 << 8) | (1 << 15);
        assert_eq!(INTENTS & PRIVILEGED, 0);
        assert_eq!(INTENTS, 4608);
        assert!(fatal_close(4004).is_some() && fatal_close(4000).is_none());
    }

    #[tokio::test]
    async fn gateway_identifies_answers_allowed_mentions_with_no_pings_and_resumes() {
        let (_dir, app, _llm) = app_with(vec![Message::assistant("Friday @everyone")]).await;
        turn_on(&app.store, Some(Surface::Discord)).unwrap();
        // The owner pairs from a DM; the account is the bot's user id.
        let code = crate::bot_channel::pairing_code(&app.store, Surface::Discord).unwrap();
        let who = crate::channel_pair::Paired { account_id: "BOT".into(), chat_id: "DM".into(), sender_id: "OWNER".into() };
        crate::channel_pair::try_pair(&app.store, crate::channel_pair::Surface::Discord, &code, &who).unwrap();
        allow(&app.store, Surface::Discord, Who::Person, "FRIEND").unwrap();
        let fake = Arc::new(Fake::default());
        let base = fake_discord(fake.clone()).await;
        let task = tokio::spawn(run(app.clone(), base, "BOT-SECRET-TOKEN".into()));
        until("the reply is posted", || !fake.posts.lock().unwrap().is_empty()).await;
        until("the client resumes", || fake.sent.lock().unwrap().iter().any(|v| v["op"] == 6)).await;
        let posts = fake.posts.lock().unwrap().clone();
        assert_eq!(posts.len(), 1, "only the allowed mention is answered: {posts:?}");
        let (channel, body) = &posts[0];
        assert_eq!(channel, "C1");
        assert_eq!(body["message_reference"]["message_id"], "m2");
        assert_eq!(body["allowed_mentions"]["parse"], json!([]));
        assert_eq!(body["content"], "Friday @everyone");
        let sent = fake.sent.lock().unwrap().clone();
        assert_eq!(sent[0]["op"], 2);
        assert_eq!(sent[0]["d"]["intents"], 4608);
        let resume = sent.iter().find(|v| v["op"] == 6).unwrap();
        assert_eq!((resume["d"]["session_id"].as_str(), resume["d"]["seq"].as_u64()), (Some("S1"), Some(2)));
        crate::bot_channel::turn_off(&app.store, Some(Surface::Discord)).unwrap();
        tokio::time::timeout(Duration::from_secs(5), task).await.expect("the gateway stops once Discord is off").unwrap().unwrap();
    }

    #[tokio::test]
    async fn a_connected_discord_bot_shows_as_connected_in_status() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Discord)).unwrap();
        let fake = Arc::new(Fake::default());
        let base = fake_discord(fake.clone()).await;
        let task = tokio::spawn(run(app.clone(), base, "BOT-SECRET-TOKEN".into()));
        until("the client resumes", || fake.sent.lock().unwrap().iter().any(|v| v["op"] == 6)).await;
        let now = crate::util::now_ts();
        let lines = bot_channel::status_lines_at(&app.store, &|_| true, now);
        let line = lines.iter().find(|l| l.starts_with("discord")).unwrap();
        assert!(line.contains(" connected") && !line.contains("not connected"), "{line}");
        let later = bot_channel::status_lines_at(&app.store, &|_| true, now + 20 * 60);
        assert!(later.iter().find(|l| l.starts_with("discord")).unwrap().contains("last seen 20 min ago"));
        task.abort();
    }

    #[tokio::test]
    async fn a_refused_token_is_reported_without_the_token() {
        let router = Router::new().route("/users/@me", get(|| async { (axum::http::StatusCode::UNAUTHORIZED, Json(json!({"message": "401: Unauthorized"}))) }));
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        let (_dir, app, _llm) = app_with(vec![]).await;
        let text = format!("{:#}", run(app, base, "BOT-SECRET-TOKEN".into()).await.unwrap_err());
        assert!(text.contains("401") && !text.contains("SECRET"), "{text}");
    }
}

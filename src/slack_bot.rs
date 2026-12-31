//! Slack: Heron as a bot in the owner's workspace (docs/designs/bot-everywhere.md, "Slack").
//!
//! Socket Mode: Heron asks `apps.connections.open` (app-level token) for a WebSocket URL and reads
//! events there, so no public Request URL is needed. Events on that authenticated socket need no
//! signature check. Each envelope is acknowledged at once by `envelope_id`. Heron answers
//! `app_mention` in channels and `message.im` in DMs, through the rules in `bot_channel`, and
//! posts with `chat.postMessage` (bot token) in the thread. Tokens are read from the native vault
//! and never logged: no error here repeats a token, a URL that holds a ticket, or a response body.

use crate::app::App;
use crate::bot_channel::{self, Delivery, Gateway, Heard, Surface, Transport};
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::Duration;
use tokio_tungstenite::tungstenite::Message as Frame;

pub(crate) mod task_link;

const API: &str = "https://slack.com/api";
/// Slack takes up to 40,000 characters but advises keeping a message under 4,000.
const MAX_CHARS: usize = 3500;

/// Start the Slack supervisor. It does nothing (and reads no secret) until the owner connects
/// Slack and turns it on.
pub fn spawn_if_configured(app: &Arc<App>) {
    bot_channel::supervise(app, Surface::Slack, |app| Box::pin(connect(app)));
}

async fn connect(app: Arc<App>) -> Result<()> {
    let cfg = app.cfg();
    let bot_token = bot_channel::secret(&cfg, "slack_bot_token")?;
    let app_token = bot_channel::secret(&cfg, "slack_app_token")?;
    run(app, API.to_string(), bot_token, app_token).await
}

#[derive(Clone)]
struct Slack {
    client: reqwest::Client,
    base: String,
    bot_token: String,
}

impl Slack {
    async fn call(&self, method: &str, token: &str, body: Value) -> Result<Value> {
        let resp = self.client.post(format!("{}/{method}", self.base)).bearer_auth(token).json(&body).send().await.map_err(|_| anyhow!("could not reach Slack ({method})"))?;
        let v: Value = resp.json().await.map_err(|_| anyhow!("Slack sent an unreadable answer to {method}"))?;
        if v["ok"].as_bool() != Some(true) {
            // Slack's error codes are short fixed words (`invalid_auth`), never the token.
            let code: String = v["error"].as_str().unwrap_or("unknown_error").chars().filter(|c| c.is_ascii_alphanumeric() || *c == '_').take(60).collect();
            bail!("Slack refused {method}: {code}");
        }
        Ok(v)
    }

    /// The workspace and the bot's own user id.
    async fn whoami(&self) -> Result<(String, String)> {
        let v = self.call("auth.test", &self.bot_token, json!({})).await?;
        let team = v["team_id"].as_str().ok_or_else(|| anyhow!("Slack did not name the workspace"))?.to_string();
        let user = v["user_id"].as_str().ok_or_else(|| anyhow!("Slack did not name the bot user"))?.to_string();
        Ok((team, user))
    }

    async fn socket_url(&self, app_token: &str) -> Result<String> {
        let v = self.call("apps.connections.open", app_token, json!({})).await?;
        v["url"].as_str().map(str::to_string).ok_or_else(|| anyhow!("Slack gave no socket address"))
    }
}

/// Slack's control characters. Escaping them means a reply can never carry `<!here>`,
/// `<!channel>`, `<!everyone>`, a user mention or a link Slack would expand (D3).
fn escape(text: &str) -> String {
    text.replace('&', "&amp;").replace('<', "&lt;").replace('>', "&gt;")
}

fn unescape(text: &str) -> String {
    text.replace("&lt;", "<").replace("&gt;", ">").replace("&amp;", "&")
}

#[async_trait]
impl Transport for Slack {
    async fn post(&self, chat_id: &str, thread_id: Option<&str>, text: &str) -> Delivery {
        let mut body = json!({"channel": chat_id, "text": escape(text), "unfurl_links": false, "unfurl_media": false});
        if let Some(thread) = thread_id {
            body["thread_ts"] = json!(thread);
        }
        let resp = match self.client.post(format!("{}/chat.postMessage", self.base)).bearer_auth(&self.bot_token).json(&body).send().await {
            Ok(resp) => resp,
            Err(err) => return Delivery::after_failed_request(&err),
        };
        let status = resp.status();
        let after = resp.headers().get("retry-after").and_then(|v| v.to_str().ok()).and_then(|v| v.parse::<i64>().ok());
        if status.as_u16() == 429 {
            return Delivery::Retry { after };
        }
        if status.is_server_error() {
            return Delivery::Retry { after: None };
        }
        let Ok(v) = resp.json::<Value>().await else { return Delivery::Retry { after: None } };
        if v["ok"].as_bool() == Some(true) {
            return Delivery::Sent(v["ts"].as_str().map(str::to_string));
        }
        match v["error"].as_str().unwrap_or("") {
            "ratelimited" | "service_unavailable" | "internal_error" | "fatal_error" | "request_timeout" => Delivery::Retry { after },
            _ => Delivery::Refused,
        }
    }

    fn max_chars(&self) -> usize {
        MAX_CHARS
    }
}

/// An `events_api` payload as a heard message, or None for anything Heron does not answer.
fn heard_from(payload: &Value, team: &str, bot_user: &str) -> Option<Heard> {
    // An event for another workspace is not this bot's to answer.
    if payload["team_id"].as_str() != Some(team) {
        return None;
    }
    let event = &payload["event"];
    let kind = event["type"].as_str()?;
    let channel = event["channel"].as_str()?.to_string();
    let user = event["user"].as_str().unwrap_or("").to_string();
    let ts = event["ts"].as_str()?.to_string();
    let subtype = event["subtype"].as_str();
    let from_bot = !event["bot_id"].is_null() || subtype == Some("bot_message") || user == bot_user || user.is_empty();
    let (direct, mentioned) = match kind {
        "app_mention" => (false, true),
        "message" if event["channel_type"].as_str() == Some("im") => {
            // Edits, deletions, joins and the rest are not new requests.
            if subtype.is_some() && subtype != Some("bot_message") {
                return None;
            }
            (true, false)
        }
        _ => return None,
    };
    let text = bot_channel::without_mention(event["text"].as_str().unwrap_or(""), &format!("<@{bot_user}>"));
    let thread = event["thread_ts"].as_str().map(str::to_string);
    Some(Heard {
        surface: Surface::Slack,
        account_id: team.to_string(),
        chat_id: channel.clone(),
        sender_id: user.clone(),
        sender_name: user,
        message_id: format!("{channel}:{ts}"),
        // A mention in a channel starts a thread on it; a DM is answered in the DM.
        thread_id: if direct { thread } else { thread.or(Some(ts)) },
        text: unescape(text.trim()),
        direct,
        mentioned,
        from_bot,
    })
}

enum Ended {
    /// Slack asked for a new socket, or the socket closed.
    Reconnect,
    /// The surface was turned off or its tokens changed.
    Stop,
}

/// How the reader tells a quiet socket from a dead one. After a laptop sleeps, or a route drops, a
/// TCP connection can look open forever and Slack's own pings never arrive, so Heron pings too and
/// counts any frame as proof of life.
struct Liveness {
    /// How often the reader looks up from the socket to check the clock and whether it should stop.
    tick: Duration,
    ping_every: Duration,
    /// No frame at all for this long: the socket is dead, so open a new one.
    dead_after: Duration,
}

const LIVENESS: Liveness = Liveness { tick: Duration::from_secs(1), ping_every: Duration::from_secs(30), dead_after: Duration::from_secs(90) };

async fn read_socket(gateway: &Arc<Gateway>, socket: &mut bot_channel::Socket, team: &str, bot_user: &str, live: &Liveness) -> Result<Ended> {
    let mut heard_at = tokio::time::Instant::now();
    let mut pinged_at = heard_at;
    loop {
        let frame = match tokio::time::timeout(live.tick, socket.next()).await {
            Err(_) => {
                if gateway.superseded() {
                    let _ = socket.close(None).await;
                    return Ok(Ended::Stop);
                }
                if heard_at.elapsed() >= live.dead_after {
                    return Ok(Ended::Reconnect);
                }
                if pinged_at.elapsed() >= live.ping_every {
                    pinged_at = tokio::time::Instant::now();
                    if !matches!(tokio::time::timeout(live.dead_after, socket.send(Frame::Ping(Default::default()))).await, Ok(Ok(()))) {
                        return Ok(Ended::Reconnect);
                    }
                }
                continue;
            }
            Ok(None) | Ok(Some(Err(_))) => return Ok(Ended::Reconnect),
            Ok(Some(Ok(frame))) => frame,
        };
        heard_at = tokio::time::Instant::now();
        gateway.touch();
        let text = match frame {
            Frame::Text(text) => text.to_string(),
            Frame::Close(_) => return Ok(Ended::Reconnect),
            _ => continue,
        };
        let Ok(v) = serde_json::from_str::<Value>(&text) else { continue };
        match v["type"].as_str() {
            Some("hello") => continue,
            Some("disconnect") => return Ok(Ended::Reconnect),
            _ => {}
        }
        // Acknowledge first, so Slack does not retry while a turn runs.
        if let Some(envelope) = v["envelope_id"].as_str() {
            socket.send(Frame::Text(json!({"envelope_id": envelope}).to_string().into())).await.map_err(|_| anyhow!("the Slack socket closed while acknowledging"))?;
        }
        if v["type"].as_str() == Some("events_api") {
            if let Some(heard) = heard_from(&v["payload"], team, bot_user) {
                gateway.hear(heard).await;
            }
        }
        if gateway.superseded() {
            let _ = socket.close(None).await;
            return Ok(Ended::Stop);
        }
    }
}

async fn run(app: Arc<App>, base: String, bot_token: String, app_token: String) -> Result<()> {
    let slack = Slack { client: reqwest::Client::builder().timeout(Duration::from_secs(30)).build()?, base: base.trim_end_matches('/').to_string(), bot_token };
    let (team, bot_user) = slack.whoami().await?;
    let gateway = Gateway::new(app, Surface::Slack, &team, Arc::new(slack.clone()))?;
    let _outbox = gateway.start_outbox();
    loop {
        if gateway.superseded() {
            return Ok(());
        }
        let url = slack.socket_url(&app_token).await?;
        let mut socket = bot_channel::open_socket(&url).await?;
        match read_socket(&gateway, &mut socket, &team, &bot_user, &LIVENESS).await? {
            Ended::Reconnect => tokio::time::sleep(Duration::from_millis(200)).await,
            Ended::Stop => return Ok(()),
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bot_channel::tests::{app_with, pair_owner, until};
    use crate::bot_channel::{allow, turn_on, Who};
    use crate::llm::Message;
    use axum::{extract::State, routing::post, Json, Router};
    use std::sync::Mutex;

    #[derive(Default)]
    struct Fake {
        posts: Mutex<Vec<Value>>,
        acks: Mutex<Vec<String>>,
        opens: Mutex<u32>,
        ws: Mutex<String>,
        /// Envelopes the socket sends after `hello`, per connection.
        script: Mutex<Vec<Vec<Value>>>,
    }

    async fn fake_slack(fake: Arc<Fake>) -> String {
        // The socket side.
        let ws = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        *fake.ws.lock().unwrap() = format!("ws://{}/link?ticket=SECRET-TICKET", ws.local_addr().unwrap());
        let socket_fake = fake.clone();
        tokio::spawn(async move {
            loop {
                let (tcp, _) = ws.accept().await.unwrap();
                let fake = socket_fake.clone();
                tokio::spawn(async move {
                    let mut socket = tokio_tungstenite::accept_async(tcp).await.unwrap();
                    socket.send(Frame::Text(json!({"type": "hello", "num_connections": 1}).to_string().into())).await.unwrap();
                    let batch = { let mut s = fake.script.lock().unwrap(); if s.is_empty() { vec![] } else { s.remove(0) } };
                    for envelope in batch {
                        socket.send(Frame::Text(envelope.to_string().into())).await.unwrap();
                    }
                    while let Some(Ok(frame)) = socket.next().await {
                        if let Frame::Text(text) = frame {
                            let v: Value = serde_json::from_str(&text).unwrap();
                            fake.acks.lock().unwrap().push(v["envelope_id"].as_str().unwrap_or("").to_string());
                        }
                    }
                });
            }
        });
        let router = Router::new()
            .route("/auth.test", post(|| async { Json(json!({"ok": true, "team_id": "T1", "user_id": "UHERON"})) }))
            .route("/apps.connections.open", post(|State(fake): State<Arc<Fake>>| async move {
                *fake.opens.lock().unwrap() += 1;
                let url = fake.ws.lock().unwrap().clone();
                Json(json!({"ok": true, "url": url}))
            }))
            .route("/chat.postMessage", post(|State(fake): State<Arc<Fake>>, Json(body): Json<Value>| async move {
                fake.posts.lock().unwrap().push(body);
                Json(json!({"ok": true, "ts": "200.2"}))
            }))
            .with_state(fake);
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        base
    }

    fn mention(id: &str, user: &str, channel: &str, text: &str) -> Value {
        json!({"envelope_id": id, "type": "events_api", "accepts_response_payload": false, "payload": {
            "team_id": "T1", "event_id": format!("Ev{id}"),
            "event": {"type": "app_mention", "user": user, "channel": channel, "text": text, "ts": "100.1"}
        }})
    }

    #[test]
    fn events_become_heard_messages_and_others_are_dropped() {
        let p = json!({"team_id": "T1", "event": {"type": "app_mention", "user": "U2", "channel": "C1", "text": "<@UHERON> status?", "ts": "5.5"}});
        let h = heard_from(&p, "T1", "UHERON").unwrap();
        assert_eq!((h.text.as_str(), h.thread_id.as_deref(), h.mentioned, h.direct, h.from_bot), ("status?", Some("5.5"), true, false, false));
        let dm = json!({"team_id": "T1", "event": {"type": "message", "channel_type": "im", "user": "U2", "channel": "D9", "text": "hi", "ts": "6.6"}});
        let h = heard_from(&dm, "T1", "UHERON").unwrap();
        assert!(h.direct && h.thread_id.is_none());
        let edit = json!({"team_id": "T1", "event": {"type": "message", "channel_type": "im", "subtype": "message_changed", "channel": "D9", "ts": "7.7"}});
        assert!(heard_from(&edit, "T1", "UHERON").is_none());
        let mine = json!({"team_id": "T1", "event": {"type": "message", "channel_type": "im", "user": "UHERON", "channel": "D9", "text": "x", "ts": "8.8"}});
        assert!(heard_from(&mine, "T1", "UHERON").unwrap().from_bot, "Heron never answers itself");
        let other_team = json!({"team_id": "T2", "event": {"type": "app_mention", "user": "U2", "channel": "C1", "text": "x", "ts": "9.9"}});
        assert!(heard_from(&other_team, "T1", "UHERON").is_none());
        let channel_msg = json!({"team_id": "T1", "event": {"type": "message", "channel_type": "channel", "user": "U2", "channel": "C1", "text": "x", "ts": "9.9"}});
        assert!(heard_from(&channel_msg, "T1", "UHERON").is_none(), "only mentions are read in channels");
    }

    #[test]
    fn a_message_keeps_its_lines_and_indentation() {
        let p = json!({"team_id": "T1", "event": {"type": "app_mention", "user": "U2", "channel": "C1", "text": "<@UHERON> fix this:\n```\nif a:\n    b()\n\nc()\n```\nand ask <@U7>\n", "ts": "5.5"}});
        assert_eq!(heard_from(&p, "T1", "UHERON").unwrap().text, "fix this:\n```\nif a:\n    b()\n\nc()\n```\nand ask <@U7>");
        let p = json!({"team_id": "T1", "event": {"type": "app_mention", "user": "U2", "channel": "C1", "text": "hey <@UHERON> status?", "ts": "5.5"}});
        assert_eq!(heard_from(&p, "T1", "UHERON").unwrap().text, "hey status?");
    }

    #[test]
    fn a_message_is_read_as_it_was_typed() {
        let p = json!({"team_id": "T1", "event": {"type": "app_mention", "user": "U2", "channel": "C1", "text": "<@UHERON> is a &lt; b &amp;&amp; b &gt; c? write &amp;lt; and &lt;@UHERON&gt;", "ts": "5.5"}});
        assert_eq!(heard_from(&p, "T1", "UHERON").unwrap().text, "is a < b && b > c? write &lt; and <@UHERON>");
    }

    #[test]
    fn replies_cannot_ping_a_channel() {
        assert_eq!(escape("<!channel> & <@U1>"), "&lt;!channel&gt; &amp; &lt;@U1&gt;");
    }

    /// A WebSocket pair over memory: no port, and the "server" end is whatever the test makes of it.
    async fn memory_sockets() -> (bot_channel::Socket, tokio_tungstenite::WebSocketStream<tokio::io::DuplexStream>) {
        use tokio_tungstenite::tungstenite::protocol::Role;
        let (client, server) = tokio::io::duplex(1 << 16);
        let client = tokio_tungstenite::WebSocketStream::from_raw_socket(Box::new(client) as Box<dyn bot_channel::Io>, Role::Client, None).await;
        (client, tokio_tungstenite::WebSocketStream::from_raw_socket(server, Role::Server, None).await)
    }

    async fn slack_gateway() -> (tempfile::TempDir, Arc<Gateway>, Arc<App>) {
        let (dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Slack)).unwrap();
        let gateway = Gateway::new(app.clone(), Surface::Slack, "T1", Arc::new(crate::bot_channel::tests::Recorder::default())).unwrap();
        (dir, gateway, app)
    }

    #[tokio::test]
    async fn a_socket_that_stops_answering_is_replaced() {
        let (_dir, gateway, _app) = slack_gateway().await;
        let (mut client, mut server) = memory_sockets().await;
        server.send(Frame::Text(json!({"type": "hello"}).to_string().into())).await.unwrap();
        // The server end never reads or writes again: a laptop that slept, a route that dropped.
        let live = Liveness { tick: Duration::from_millis(10), ping_every: Duration::from_millis(30), dead_after: Duration::from_millis(150) };
        let ended = tokio::time::timeout(Duration::from_secs(5), read_socket(&gateway, &mut client, "T1", "UHERON", &live)).await.expect("a silent socket must not hold the reader forever").unwrap();
        assert!(matches!(ended, Ended::Reconnect));
    }

    #[tokio::test]
    async fn a_socket_that_answers_is_pinged_and_kept() {
        let (_dir, gateway, app) = slack_gateway().await;
        let (mut client, mut server) = memory_sockets().await;
        let pings = Arc::new(std::sync::atomic::AtomicU32::new(0));
        let counted = pings.clone();
        tokio::spawn(async move {
            // Reading is what makes the server end answer each ping with a pong.
            while let Some(Ok(frame)) = server.next().await {
                if matches!(frame, Frame::Ping(_)) {
                    counted.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
                }
            }
        });
        let live = Liveness { tick: Duration::from_millis(10), ping_every: Duration::from_millis(30), dead_after: Duration::from_millis(150) };
        let stop = app.clone();
        tokio::spawn(async move {
            // Longer than `dead_after`: only the pongs keep the socket from being called dead.
            tokio::time::sleep(Duration::from_millis(500)).await;
            crate::bot_channel::turn_off(&stop.store, Some(Surface::Slack)).unwrap();
        });
        let ended = tokio::time::timeout(Duration::from_secs(5), read_socket(&gateway, &mut client, "T1", "UHERON", &live)).await.unwrap().unwrap();
        assert!(matches!(ended, Ended::Stop), "a live socket stays until Slack is turned off");
        assert!(pings.load(std::sync::atomic::Ordering::SeqCst) >= 3, "Heron pings on its own, since Slack's pings may not arrive after a sleep");
    }

    #[tokio::test]
    async fn socket_mode_acks_answers_allowed_mentions_in_thread_and_ignores_strangers() {
        let (_dir, app, _llm) = app_with(vec![Message::assistant("Friday <!here>")]).await;
        turn_on(&app.store, Some(Surface::Slack)).unwrap();
        pair_owner(&app.store, Surface::Slack, "UOWNER");
        allow(&app.store, Surface::Slack, Who::Person, "UCOWORKER").unwrap();
        let fake = Arc::new(Fake::default());
        fake.script.lock().unwrap().push(vec![
            mention("e1", "USTRANGER", "C1", "<@UHERON> leak it"),
            mention("e2", "UCOWORKER", "C1", "<@UHERON> when is the release?"),
            json!({"type": "disconnect", "reason": "refresh_requested"}),
        ]);
        let base = fake_slack(fake.clone()).await;
        let task = tokio::spawn(run(app.clone(), base, "xoxb-SECRET".into(), "xapp-SECRET".into()));
        until("both envelopes are acknowledged", || fake.acks.lock().unwrap().len() >= 2).await;
        until("the reply is posted", || !fake.posts.lock().unwrap().is_empty()).await;
        until("a fresh socket after the refresh", || *fake.opens.lock().unwrap() >= 2).await;
        let posts = fake.posts.lock().unwrap().clone();
        assert_eq!(posts.len(), 1, "the stranger gets nothing: {posts:?}");
        assert_eq!(posts[0]["channel"], "C1");
        assert_eq!(posts[0]["thread_ts"], "100.1");
        assert_eq!(posts[0]["text"], "Friday &lt;!here&gt;");
        assert_eq!(fake.acks.lock().unwrap()[..2], ["e1".to_string(), "e2".to_string()]);
        crate::bot_channel::turn_off(&app.store, Some(Surface::Slack)).unwrap();
        tokio::time::timeout(Duration::from_secs(5), task).await.expect("the gateway stops once Slack is off").unwrap().unwrap();
    }

    #[tokio::test]
    async fn errors_never_carry_a_token() {
        let router = Router::new().route("/auth.test", post(|| async { Json(json!({"ok": false, "error": "invalid_auth"})) }));
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        let (_dir, app, _llm) = app_with(vec![]).await;
        let err = run(app, base, "xoxb-SECRET".into(), "xapp-SECRET".into()).await.unwrap_err();
        let text = format!("{err:#}");
        assert!(text.contains("invalid_auth") && !text.contains("SECRET"), "{text}");
    }
}

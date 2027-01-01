//! Microsoft Teams: Heron as a bot in the owner's tenant (docs/designs/bot-everywhere.md, "Teams").
//!
//! Off unless the owner sets `teams_socket_mode_preview` to `on`. Teams' generally available
//! delivery is an HTTPS endpoint on the public internet, which a local Heron does not have. Socket
//! mode (public preview, new bots only) lets Heron open the connection instead: it gets a token for
//! its Entra app registration (client credentials, scope `https://api.botframework.com/.default`),
//! calls `POST https://{geo}.botapi.skype.com/v3/websockets/connect` for each of amer, emea and
//! apac, and opens the Azure SignalR socket it is given. Heron speaks the small part of the SignalR
//! JSON hub protocol that needs (negotiate, handshake, invocations with client results, pings),
//! answers every `Activity` envelope with a reply frame at once, and replaces each socket before
//! its token expires. Activities on the authenticated socket need no per-message token check.
//! Replies go out over the Bot Connector REST API to the activity's `serviceUrl`.
//!
//! If Microsoft withdraws socket mode, the fallback is the HTTPS endpoint, which needs a relay
//! (design D7). The client secret and every token are read from the vault or memory only and are
//! never logged.

use crate::app::App;
use crate::bot_channel::{self, Delivery, Gateway, Heard, Surface, Transport};
use anyhow::{anyhow, bail, Result};
use async_trait::async_trait;
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio_tungstenite::tungstenite::Message as Frame;

const LOGIN: &str = "https://login.microsoftonline.com";
const REGIONS: [&str; 3] = ["amer", "emea", "apac"];
/// Teams takes about 28 KB per message; plain text well under that.
const MAX_CHARS: usize = 4000;
/// The SignalR record separator.
const RS: char = '\u{1e}';

/// Start the Teams supervisor. It does nothing (and reads no secret) until the owner connects
/// Teams, turns on the preview flag, and turns Teams on.
pub fn spawn_if_configured(app: &Arc<App>) {
    bot_channel::supervise(app, Surface::Teams, |app| Box::pin(connect(app)));
}

/// The places Heron talks to. Real Microsoft hosts in production; local fakes in tests.
#[derive(Clone)]
struct Endpoints {
    login: String,
    /// `{geo}` is replaced by the region.
    connect: String,
    regions: Vec<String>,
    /// Hosts a `serviceUrl` may name. A token is sent nowhere else.
    service_hosts: Vec<String>,
}

impl Endpoints {
    fn microsoft() -> Self {
        Endpoints {
            login: LOGIN.into(),
            connect: "https://{geo}.botapi.skype.com/v3/websockets/connect".into(),
            regions: REGIONS.iter().map(|r| r.to_string()).collect(),
            service_hosts: vec!["trafficmanager.net".into(), "botframework.com".into(), "botframework.us".into(), "teams.microsoft.com".into()],
        }
    }
}

/// The preview flag, the app id and the tenant id, or why Teams cannot start.
fn settings(app: &App) -> Result<(String, String)> {
    let store = &app.store;
    let on = bot_channel::setting(store, Surface::Teams, "teams_socket_mode_preview").is_some_and(|v| matches!(v.to_ascii_lowercase().as_str(), "on" | "true" | "1" | "yes"));
    if !on {
        bail!("Teams socket mode is a Microsoft preview and is off: heron bot set teams teams_socket_mode_preview on");
    }
    let app_id = bot_channel::setting(store, Surface::Teams, "teams_app_id").ok_or_else(|| anyhow!("set the app id: heron bot set teams teams_app_id <id>"))?;
    let tenant = bot_channel::setting(store, Surface::Teams, "teams_tenant_id").ok_or_else(|| anyhow!("set the tenant id: heron bot set teams teams_tenant_id <id>"))?;
    Ok((app_id, tenant))
}

async fn connect(app: Arc<App>) -> Result<()> {
    let (app_id, tenant) = match settings(&app) {
        Ok(found) => found,
        Err(err) => {
            // Waits for the owner instead of retrying every few seconds.
            eprintln!("HERON Teams: {err}");
            tokio::time::sleep(Duration::from_secs(30)).await;
            return Ok(());
        }
    };
    let secret = bot_channel::secret(&app.cfg(), "teams_client_secret")?;
    run(app, Endpoints::microsoft(), app_id, tenant, secret).await
}

/// The bot's access token, cached until shortly before it expires.
/// The longest a token or a socket is kept, whatever the answer says.
const A_DAY: u64 = 24 * 60 * 60;

struct Tokens {
    client: reqwest::Client,
    login: String,
    app_id: String,
    tenant: String,
    secret: String,
    cached: Mutex<Option<(String, std::time::Instant)>>,
}

impl Tokens {
    async fn get(&self) -> Result<String> {
        if let Some((token, until)) = self.cached.lock().unwrap_or_else(|e| e.into_inner()).clone() {
            if std::time::Instant::now() < until {
                return Ok(token);
            }
        }
        let url = format!("{}/{}/oauth2/v2.0/token", self.login.trim_end_matches('/'), self.tenant);
        let form = [("grant_type", "client_credentials"), ("client_id", self.app_id.as_str()), ("client_secret", self.secret.as_str()), ("scope", "https://api.botframework.com/.default")];
        let resp = self.client.post(url).form(&form).send().await.map_err(|err| anyhow::Error::new(err.without_url()).context("could not reach Microsoft sign-in"))?;
        let status = resp.status();
        let v: Value = resp.json().await.unwrap_or(Value::Null);
        let Some(token) = v["access_token"].as_str() else {
            // `error` is a short code such as `invalid_client`; the description can echo ids, so it is left out.
            let code: String = v["error"].as_str().unwrap_or("").chars().filter(|c| c.is_ascii_alphanumeric() || *c == '_').take(40).collect();
            bail!("Microsoft sign-in refused the bot (HTTP {}, {code})", status.as_u16());
        };
        let secs = v["expires_in"].as_u64().unwrap_or(3600).saturating_sub(300).clamp(60, A_DAY);
        *self.cached.lock().unwrap_or_else(|e| e.into_inner()) = Some((token.to_string(), std::time::Instant::now() + Duration::from_secs(secs)));
        Ok(token.to_string())
    }
}

struct Teams {
    client: reqwest::Client,
    tokens: Arc<Tokens>,
    store: crate::store::Store,
    service_hosts: Vec<String>,
}

fn service_key(conversation: &str) -> String {
    format!("bot:teams:service:{conversation}")
}

/// A `serviceUrl` Heron may send its token to: https on a Microsoft bot host, or this computer in tests.
fn service_ok(url: &str, hosts: &[String]) -> bool {
    let Ok(parsed) = url::Url::parse(url) else { return false };
    let host = parsed.host_str().unwrap_or("");
    match parsed.scheme() {
        "https" => hosts.iter().any(|h| host == h || host.ends_with(&format!(".{h}"))),
        "http" => host == "127.0.0.1" && hosts.iter().any(|h| h == "127.0.0.1"),
        _ => false,
    }
}

#[async_trait]
impl Transport for Teams {
    async fn post(&self, chat_id: &str, thread_id: Option<&str>, text: &str) -> Delivery {
        let Some(service) = self.store.kv_get(&service_key(chat_id)).filter(|s| service_ok(s, &self.service_hosts)) else {
            return Delivery::Refused;
        };
        let token = match self.tokens.get().await {
            Ok(token) => token,
            // Without network nothing was sent, so the reply is kept and the try is not counted.
            Err(err) => return err.downcast_ref::<reqwest::Error>().map(Delivery::after_failed_request).unwrap_or(Delivery::Retry { after: Some(60) }),
        };
        let conversation: String = url::form_urlencoded::byte_serialize(chat_id.as_bytes()).collect();
        let mut url = format!("{}/v3/conversations/{conversation}/activities", service.trim_end_matches('/'));
        let mut body = json!({"type": "message", "text": text, "textFormat": "plain"});
        if let Some(reply_to) = thread_id {
            let reply: String = url::form_urlencoded::byte_serialize(reply_to.as_bytes()).collect();
            url.push_str(&format!("/{reply}"));
            body["replyToId"] = json!(reply_to);
        }
        let resp = match self.client.post(url).bearer_auth(token).json(&body).send().await {
            Ok(resp) => resp,
            Err(err) => return Delivery::after_failed_request(&err),
        };
        let status = resp.status();
        let after = resp.headers().get("retry-after").and_then(|v| v.to_str().ok()).and_then(|v| v.parse::<i64>().ok());
        if status.as_u16() == 429 || status.is_server_error() {
            return Delivery::Retry { after };
        }
        if status.as_u16() == 401 {
            self.tokens.cached.lock().unwrap_or_else(|e| e.into_inner()).take();
            return Delivery::Retry { after: Some(5) };
        }
        if !status.is_success() {
            return Delivery::Refused;
        }
        Delivery::Sent(resp.json::<Value>().await.ok().and_then(|v| v["id"].as_str().map(str::to_string)))
    }

    fn max_chars(&self) -> usize {
        MAX_CHARS
    }
}

/// What the person wrote: without the bot's own mention and Teams' markup, with everyone else's
/// name, the lines and the indentation as they were.
fn plain_text(activity: &Value, bot: &str) -> String {
    use regex::Regex;
    use std::sync::OnceLock;
    static LINE: OnceLock<Regex> = OnceLock::new();
    static TAG: OnceLock<Regex> = OnceLock::new();
    let mut text = activity["text"].as_str().unwrap_or("").to_string();
    for m in activity["entities"].as_array().into_iter().flatten().filter(|m| m["type"].as_str() == Some("mention") && m["mentioned"]["id"].as_str() == Some(bot)) {
        if let Some(own) = m["text"].as_str().filter(|own| !own.is_empty()) {
            text = bot_channel::without_mention(&text, own);
        }
    }
    // Only the tags Teams writes are markup. Any other "<" is something the person typed.
    let line = LINE.get_or_init(|| Regex::new(r"(?i)<br\s*/?>|</(?:p|div|li|h[1-6]|blockquote|pre)>").unwrap());
    let tag = TAG.get_or_init(|| Regex::new(r"(?i)</?(?:at|p|div|span|br|b|strong|i|em|u|s|strike|a|code|pre|ul|ol|li|h[1-6]|blockquote|img|attachment)(?:\s[^<>]*)?/?>").unwrap());
    let text = tag.replace_all(&line.replace_all(&text, "\n"), "").into_owned();
    text.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&#39;", "'").replace("&amp;", "&").trim().to_string()
}

/// A message activity as a heard message, or None for anything Heron does not answer.
fn heard_from(activity: &Value, app_id: &str, tenant: &str) -> Option<Heard> {
    if activity["type"].as_str() != Some("message") {
        return None;
    }
    // Single tenant: an activity from another tenant is not this bot's to answer.
    let activity_tenant = activity["conversation"]["tenantId"].as_str().or(activity["channelData"]["tenant"]["id"].as_str());
    if activity_tenant != Some(tenant) {
        return None;
    }
    let bot = activity["recipient"]["id"].as_str().unwrap_or("");
    let conversation = activity["conversation"]["id"].as_str()?.to_string();
    let id = activity["id"].as_str()?.to_string();
    let from = &activity["from"];
    let sender = from["aadObjectId"].as_str().or(from["id"].as_str())?.to_string();
    let direct = activity["conversation"]["conversationType"].as_str() == Some("personal");
    let mentioned = activity["entities"].as_array().is_some_and(|e| e.iter().any(|m| m["type"].as_str() == Some("mention") && m["mentioned"]["id"].as_str() == Some(bot)));
    let from_bot = from["role"].as_str() == Some("bot") || from["id"].as_str() == Some(bot) || bot.is_empty();
    Some(Heard {
        surface: Surface::Teams,
        account_id: app_id.to_string(),
        chat_id: conversation,
        sender_id: sender,
        sender_name: from["name"].as_str().unwrap_or("").to_string(),
        message_id: id.clone(),
        thread_id: Some(id),
        text: plain_text(activity, bot),
        direct,
        mentioned,
        from_bot,
    })
}

/// One SignalR record as JSON text, with its separator.
fn record(v: &Value) -> Frame {
    Frame::Text(format!("{v}{RS}").into())
}

/// Swap `http(s)` for `ws(s)` and add the connection token and access token to the query.
fn socket_address(url: &str, connection_token: &str, access_token: &str) -> Result<String> {
    let mut parsed = url::Url::parse(url).map_err(|_| anyhow!("Teams gave an unusable socket address"))?;
    let scheme = match parsed.scheme() {
        "https" => "wss",
        "http" => "ws",
        _ => bail!("Teams gave an unusable socket address"),
    };
    parsed.set_scheme(scheme).map_err(|_| anyhow!("Teams gave an unusable socket address"))?;
    parsed.query_pairs_mut().append_pair("id", connection_token).append_pair("access_token", access_token);
    Ok(parsed.to_string())
}

fn negotiate_address(url: &str) -> Result<String> {
    let mut parsed = url::Url::parse(url).map_err(|_| anyhow!("Teams gave an unusable socket address"))?;
    let path = format!("{}/negotiate", parsed.path().trim_end_matches('/'));
    parsed.set_path(&path);
    parsed.query_pairs_mut().append_pair("negotiateVersion", "1");
    Ok(parsed.to_string())
}

struct Opened {
    socket: bot_channel::Socket,
    connection_id: String,
    expires: tokio::time::Instant,
    /// Records that came in the same frame as `SocketReady`. They are answered before any other.
    held: String,
}

/// Steps 1–3 of socket mode: connect, negotiate, open, handshake, wait for `SocketReady`.
async fn open_region(client: &reqwest::Client, tokens: &Tokens, endpoints: &Endpoints, region: &str, replaces: Option<&str>) -> Result<Opened> {
    let token = tokens.get().await?;
    let mut req = client.post(endpoints.connect.replace("{geo}", region)).bearer_auth(&token).header("content-length", "0");
    if let Some(old) = replaces {
        req = req.header("x-ms-socket-replaces-connection-id", old);
    }
    let resp = req.send().await.map_err(|_| anyhow!("could not reach Teams ({region})"))?;
    let status = resp.status().as_u16();
    if status == 401 || status == 403 {
        bail!("Teams refused socket mode for this bot (HTTP {status}). Is socket mode on for it in Developer Portal, and is it a new bot?");
    }
    if !(200..300).contains(&status) {
        bail!("Teams could not connect ({region}, HTTP {status})");
    }
    let v: Value = resp.json().await.map_err(|_| anyhow!("Teams sent an unreadable answer"))?;
    if v["protocolVersion"].as_u64() != Some(1) {
        bail!("Teams offered a socket protocol Heron does not speak");
    }
    let (mut url, mut access) = (v["url"].as_str().ok_or_else(|| anyhow!("Teams gave no socket address"))?.to_string(), v["accessToken"].as_str().ok_or_else(|| anyhow!("Teams gave no socket token"))?.to_string());
    let expires_in = v["expiresIn"].as_u64().unwrap_or(3600).min(A_DAY);
    // SignalR negotiate, following at most two redirects.
    let mut negotiated = Value::Null;
    for _ in 0..3 {
        let resp = client.post(negotiate_address(&url)?).bearer_auth(&access).header("content-length", "0").send().await.map_err(|_| anyhow!("could not reach the Teams socket service"))?;
        if !resp.status().is_success() {
            bail!("the Teams socket service refused (HTTP {})", resp.status().as_u16());
        }
        negotiated = resp.json().await.map_err(|_| anyhow!("the Teams socket service sent an unreadable answer"))?;
        match (negotiated["url"].as_str(), negotiated["accessToken"].as_str()) {
            (Some(next), Some(next_token)) => {
                url = next.to_string();
                access = next_token.to_string();
            }
            _ => break,
        }
    }
    let connection_token = negotiated["connectionToken"].as_str().or(negotiated["connectionId"].as_str()).ok_or_else(|| anyhow!("the Teams socket service gave no connection"))?.to_string();
    let mut socket = bot_channel::open_socket(&socket_address(&url, &connection_token, &access)?).await?;
    socket.send(Frame::Text(format!("{}{RS}", json!({"protocol": "json", "version": 1})).into())).await.map_err(|_| anyhow!("the Teams socket closed during the handshake"))?;
    // The handshake answer (`{}`), then `SocketReady`, within 30 seconds.
    let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
    loop {
        let frame = tokio::time::timeout_at(deadline, socket.next()).await.map_err(|_| anyhow!("no SocketReady from Teams within 30 seconds"))?;
        let Some(Ok(Frame::Text(text))) = frame else { bail!("the Teams socket closed before it was ready") };
        let mut rest = text.as_str();
        while !rest.is_empty() {
            let (part, after) = rest.split_once(RS).unwrap_or((rest, ""));
            rest = after;
            let v: Value = serde_json::from_str(part).unwrap_or(Value::Null);
            if !v["error"].is_null() && v["type"].is_null() {
                bail!("the Teams socket refused the handshake");
            }
            if v["type"].as_u64() == Some(1) && v["target"].as_str() == Some("SocketReady") {
                let id = v["arguments"][0]["connectionId"].as_str().unwrap_or("").to_string();
                return Ok(Opened { socket, connection_id: id, expires: tokio::time::Instant::now() + Duration::from_secs(expires_in), held: rest.to_string() });
            }
        }
    }
}

enum Ended {
    Refresh,
    Reconnect,
    Disabled,
    Stop,
}

/// The reply frame for one envelope (status 200 once handled).
fn reply_frame(envelope: &Value, status: u16) -> Value {
    json!({"protocolVersion": 1, "envelopeId": envelope["envelopeId"], "status": status, "ts": chrono::Utc::now().timestamp_millis()})
}

/// Step 4–6 for one socket: answer envelopes, ping, and end on close, refresh or stop.
async fn serve_socket(gateway: &Arc<Gateway>, opened: &mut Opened, app_id: &str, tenant: &str, hosts: &[String]) -> Result<Ended> {
    let store = &gateway.app.store;
    let refresh_at = opened.expires.checked_sub(Duration::from_secs(60)).unwrap_or(opened.expires);
    let mut ping = tokio::time::interval(Duration::from_secs(15));
    let mut check = tokio::time::interval(Duration::from_secs(1));
    loop {
        let held = std::mem::take(&mut opened.held);
        let text = if !held.is_empty() { held } else { tokio::select! {
            _ = tokio::time::sleep_until(refresh_at) => return Ok(Ended::Refresh),
            _ = ping.tick() => {
                opened.socket.send(record(&json!({"type": 6}))).await.map_err(|_| anyhow!("the Teams socket closed"))?;
                continue;
            }
            _ = check.tick() => {
                if gateway.superseded() {
                    let _ = opened.socket.send(record(&json!({"type": 7}))).await;
                    let _ = opened.socket.close(None).await;
                    return Ok(Ended::Stop);
                }
                continue;
            }
            frame = opened.socket.next() => match frame {
                None | Some(Err(_)) => return Ok(Ended::Reconnect),
                Some(Ok(Frame::Text(text))) => text.to_string(),
                Some(Ok(Frame::Close(_))) => return Ok(Ended::Reconnect),
                Some(Ok(_)) => continue,
            },
        } };
        gateway.touch();
        for part in text.split(RS).filter(|p| !p.trim().is_empty()) {
            let Ok(v) = serde_json::from_str::<Value>(part) else { continue };
            match (v["type"].as_u64(), v["target"].as_str()) {
                (Some(1), Some("Activity")) => {
                    let envelope = &v["arguments"][0];
                    if envelope["protocolVersion"].as_u64() != Some(1) {
                        continue;
                    }
                    let activity = &envelope["payload"];
                    let mut status = 200;
                    if let Some(heard) = heard_from(activity, app_id, tenant) {
                        // Remember where replies to this conversation go.
                        match activity["serviceUrl"].as_str() {
                            Some(service) if service_ok(service, hosts) => {
                                let _ = store.kv_set(&service_key(&heard.chat_id), service);
                                gateway.hear(heard).await;
                            }
                            _ => status = 400,
                        }
                    }
                    if let Some(invocation) = v["invocationId"].as_str() {
                        opened.socket.send(record(&json!({"type": 3, "invocationId": invocation, "result": reply_frame(envelope, status)}))).await.map_err(|_| anyhow!("the Teams socket closed"))?;
                    }
                }
                (Some(1), Some("SocketClosing")) => {
                    let notice = &v["arguments"][0];
                    match notice["code"].as_str() {
                        Some("SocketModeDisabled") => return Ok(Ended::Disabled),
                        Some("Replaced") => return Ok(Ended::Refresh),
                        _ if notice["reconnect"].as_bool() == Some(false) => return Ok(Ended::Disabled),
                        _ => return Ok(Ended::Reconnect),
                    }
                }
                (Some(1), _) => {
                    // Any other call that wants a result gets an empty one, so ACS is not left waiting.
                    if let Some(invocation) = v["invocationId"].as_str() {
                        opened.socket.send(record(&json!({"type": 3, "invocationId": invocation, "result": null}))).await.map_err(|_| anyhow!("the Teams socket closed"))?;
                    }
                }
                (Some(7), _) => return Ok(Ended::Reconnect),
                _ => {}
            }
        }
    }
}

/// The socket address carries a token in its query; an error that quotes it must not reach a log.
fn redact_urls(text: &str) -> String {
    text.split(' ')
        .map(|word| {
            if let (true, Some(at)) = (word.contains("://"), word.find('?')) {
                format!("{}?[redacted]", &word[..at])
            } else if let Some(at) = word.find("token=") {
                format!("{}token=[redacted]", &word[..at])
            } else {
                word.to_string()
            }
        })
        .collect::<Vec<_>>()
        .join(" ")
}

/// How long a region waits before opening again: 1, 2, 4, 8, then 15 seconds.
fn backoff(attempt: u32) -> u64 {
    [1u64, 2, 4, 8, 15][(attempt as usize).min(4)]
}

/// A socket that held this long was a healthy one: the next failure starts the waits over.
const HEALTHY_SECS: u64 = 30;

/// A socket that failed in the middle (a send that did not go, a reset) is a dropped connection:
/// the region opens a new one. Returning the error would leave the region dead, and the whole bot
/// would only notice once every region had ended.
fn settle(ended: Result<Ended>, region: &str) -> Ended {
    ended.unwrap_or_else(|err| {
        eprintln!("HERON Teams ({region}): the socket failed: {}; opening a new one", redact_urls(&format!("{err:#}")));
        Ended::Reconnect
    })
}

async fn run_region(gateway: Arc<Gateway>, client: reqwest::Client, tokens: Arc<Tokens>, endpoints: Endpoints, region: String, app_id: String, tenant: String) -> Result<()> {
    let mut attempt = 0u32;
    let mut replaces: Option<String> = None;
    loop {
        if gateway.superseded() {
            return Ok(());
        }
        let mut opened = match open_region(&client, &tokens, &endpoints, &region, replaces.as_deref()).await {
            Ok(opened) => opened,
            Err(err) => {
                let text = redact_urls(&format!("{err:#}"));
                if text.contains("HTTP 401") || text.contains("HTTP 403") || text.contains("refused the bot") {
                    return Err(err);
                }
                let wait = backoff(attempt);
                attempt += 1;
                eprintln!("HERON Teams ({region}): {text}; trying again in {wait}s");
                tokio::time::sleep(Duration::from_secs(wait)).await;
                continue;
            }
        };
        replaces = None;
        let opened_at = std::time::Instant::now();
        let ended = settle(serve_socket(&gateway, &mut opened, &app_id, &tenant, &endpoints.service_hosts).await, &region);
        if opened_at.elapsed() >= Duration::from_secs(HEALTHY_SECS) {
            attempt = 0;
        }
        match ended {
            Ended::Stop => return Ok(()),
            Ended::Disabled => bail!("Teams turned socket mode off for this bot"),
            Ended::Reconnect => {
                let wait = backoff(attempt);
                attempt += 1;
                tokio::time::sleep(Duration::from_secs(wait)).await;
            }
            Ended::Refresh => {
                // Open the replacement first, then let the old socket finish for five seconds.
                replaces = Some(opened.connection_id.clone());
                let old = opened;
                tokio::spawn(async move {
                    let mut old = old;
                    tokio::time::sleep(Duration::from_secs(5)).await;
                    let _ = old.socket.close(None).await;
                });
            }
        }
    }
}

async fn run(app: Arc<App>, endpoints: Endpoints, app_id: String, tenant: String, secret: String) -> Result<()> {
    let client = reqwest::Client::builder().timeout(Duration::from_secs(30)).build()?;
    let tokens = Arc::new(Tokens { client: client.clone(), login: endpoints.login.clone(), app_id: app_id.clone(), tenant: tenant.clone(), secret, cached: Mutex::new(None) });
    // Fail early on a wrong secret, before any socket.
    tokens.get().await?;
    let teams = Teams { client: client.clone(), tokens: tokens.clone(), store: app.store.clone(), service_hosts: endpoints.service_hosts.clone() };
    let gateway = Gateway::new(app, Surface::Teams, &app_id, Arc::new(teams))?;
    let _outbox = gateway.start_outbox();
    let regions = endpoints.regions.clone();
    run_all(regions.into_iter().map(|region| run_region(gateway.clone(), client.clone(), tokens.clone(), endpoints.clone(), region, app_id.clone(), tenant.clone()))).await
}

/// Run every region at once. Waiting for all of them would leave a region that gave up dead until
/// the others ended too, with the supervisor never told; the first failure ends them all instead.
async fn run_all(regions: impl IntoIterator<Item = impl std::future::Future<Output = Result<()>>>) -> Result<()> {
    futures_util::future::try_join_all(regions).await.map(|_| ())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::bot_channel::tests::{app_with, until};
    use crate::bot_channel::{allow, turn_on, Who};
    use crate::llm::Message;
    use axum::{extract::State, routing::post, Json, Router};

    #[derive(Default)]
    struct Fake {
        base: Mutex<String>,
        ws: Mutex<String>,
        posts: Mutex<Vec<(String, Value)>>,
        results: Mutex<Vec<Value>>,
        connects: Mutex<u32>,
        handshakes: Mutex<Vec<String>>,
        flap: std::sync::atomic::AtomicBool,
        /// Everything the service has to say arrives in one frame, the handshake answer first.
        one_frame: std::sync::atomic::AtomicBool,
    }

    fn activity(id: &str, from: &str, text: &str, mention: bool, base: &str) -> Value {
        let entities = if mention { json!([{"type": "mention", "mentioned": {"id": "28:APP", "name": "Heron"}, "text": "<at>Heron</at>"}]) } else { json!([]) };
        json!({"type": "message", "id": id, "text": text, "serviceUrl": base, "entities": entities,
               "from": {"id": format!("29:{from}"), "aadObjectId": from, "name": "Sam"},
               "recipient": {"id": "28:APP", "name": "Heron"},
               "conversation": {"id": "19:room@thread.tacv2;messageid=1", "conversationType": "channel", "tenantId": "TENANT"}})
    }

    async fn fake_teams(fake: Arc<Fake>) -> String {
        let ws = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        *fake.ws.lock().unwrap() = format!("http://{}/client/?hub=bothub", ws.local_addr().unwrap());
        let socket_fake = fake.clone();
        tokio::spawn(async move {
            loop {
                let (mut tcp, _) = ws.accept().await.unwrap();
                let fake = socket_fake.clone();
                tokio::spawn(async move {
                    // SignalR negotiate is plain HTTP on the same host as the socket.
                    let mut head = [0u8; 4];
                    let _ = tcp.peek(&mut head).await;
                    if &head == b"POST" {
                        use tokio::io::{AsyncReadExt, AsyncWriteExt};
                        let mut buf = vec![0u8; 8192];
                        let _ = tcp.read(&mut buf).await;
                        let body = json!({"connectionId": "c1", "connectionToken": "ct1", "negotiateVersion": 1, "availableTransports": [{"transport": "WebSockets"}]}).to_string();
                        let reply = format!("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{body}", body.len());
                        let _ = tcp.write_all(reply.as_bytes()).await;
                        return;
                    }
                    let mut socket = tokio_tungstenite::accept_async(tcp).await.unwrap();
                    let Some(Ok(Frame::Text(hs))) = socket.next().await else { return };
                    fake.handshakes.lock().unwrap().push(hs.to_string());
                    let one_frame = fake.one_frame.load(std::sync::atomic::Ordering::SeqCst);
                    let ready = json!({"type": 1, "target": "SocketReady", "arguments": [{"protocolVersion": 1, "botKey": "APP", "connectionId": "conn-1"}]});
                    let mut frame = format!("{{}}{RS}{ready}{RS}");
                    if !one_frame {
                        socket.send(Frame::Text(format!("{{}}{RS}").into())).await.unwrap();
                        socket.send(record(&ready)).await.unwrap();
                    }
                    if fake.flap.load(std::sync::atomic::Ordering::SeqCst) {
                        return;
                    }
                    let base = fake.base.lock().unwrap().clone();
                    for (n, (id, from, text, mention)) in [("a1", "STRANGER", "<at>Heron</at> leak", true), ("a2", "FRIEND", "<at>Heron</at> when is the release?", true)].into_iter().enumerate() {
                        let envelope = json!({"protocolVersion": 1, "type": "activity", "envelopeId": format!("env-{id}"), "botKey": "APP", "deadlineMs": 25000, "ackRequired": true, "headers": {}, "payload": activity(id, from, text, mention, &base)});
                        let call = json!({"type": 1, "invocationId": n.to_string(), "target": "Activity", "arguments": [envelope]});
                        if one_frame {
                            frame.push_str(&format!("{call}{RS}"));
                        } else {
                            socket.send(record(&call)).await.unwrap();
                        }
                    }
                    if one_frame {
                        socket.send(Frame::Text(frame.into())).await.unwrap();
                    }
                    while let Some(Ok(frame)) = socket.next().await {
                        if let Frame::Text(text) = frame {
                            for part in text.split(RS).filter(|p| !p.is_empty()) {
                                let v: Value = serde_json::from_str(part).unwrap();
                                if v["type"] == 3 {
                                    fake.results.lock().unwrap().push(v);
                                }
                            }
                        }
                    }
                });
            }
        });
        let router = Router::new()
            .route("/TENANT/oauth2/v2.0/token", post(|| async { Json(json!({"access_token": "BOT-TOKEN", "expires_in": 3600})) }))
            .route("/v3/websockets/connect", post(|State(fake): State<Arc<Fake>>| async move {
                *fake.connects.lock().unwrap() += 1;
                Json(json!({"url": fake.ws.lock().unwrap().clone(), "accessToken": "SOCKET-TOKEN", "expiresIn": 3600, "protocolVersion": 1}))
            }))
            .route("/v3/conversations/{conv}/activities/{id}", post(|State(fake): State<Arc<Fake>>, axum::extract::Path((conv, id)): axum::extract::Path<(String, String)>, Json(body): Json<Value>| async move {
                fake.posts.lock().unwrap().push((format!("{conv}|{id}"), body));
                Json(json!({"id": "r1"}))
            }))
            .with_state(fake.clone());
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        *fake.base.lock().unwrap() = base.clone();
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        base
    }

    #[tokio::test]
    async fn a_sign_in_that_claims_to_last_forever_is_kept_for_a_day() {
        let router = Router::new().route("/TENANT/oauth2/v2.0/token", post(|| async { Json(json!({"access_token": "BOT-TOKEN", "expires_in": u64::MAX})) }));
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let login = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        let tokens = Tokens { client: reqwest::Client::new(), login, tenant: "TENANT".into(), app_id: "APP".into(), secret: "S".into(), cached: Default::default() };
        assert_eq!(tokens.get().await.unwrap(), "BOT-TOKEN");
    }

    #[test]
    fn activities_become_heard_and_mentions_are_stripped() {
        let a = activity("x", "U", "<at>Heron</at>&nbsp;what's <b>new</b>?", true, "https://smba.trafficmanager.net/amer/");
        let h = heard_from(&a, "APP", "TENANT").unwrap();
        assert_eq!((h.text.as_str(), h.mentioned, h.direct, h.sender_id.as_str()), ("what's new?", true, false, "U"));
        assert!(heard_from(&a, "APP", "OTHER-TENANT").is_none(), "single tenant only");
        let mut bot = a.clone();
        bot["from"]["role"] = json!("bot");
        assert!(heard_from(&bot, "APP", "TENANT").unwrap().from_bot);
        let mut typing = a.clone();
        typing["type"] = json!("typing");
        assert!(heard_from(&typing, "APP", "TENANT").is_none());
    }

    #[test]
    fn a_teams_message_keeps_other_names_signs_and_lines() {
        let said = |text: &str, entities: Value| {
            let mut a = activity("x", "U", text, true, "https://smba.trafficmanager.net/amer/");
            a["entities"] = entities;
            heard_from(&a, "APP", "TENANT").unwrap().text
        };
        let heron = json!({"type": "mention", "mentioned": {"id": "28:APP", "name": "Heron"}, "text": "<at>Heron</at>"});
        let dana = json!({"type": "mention", "mentioned": {"id": "29:DANA", "name": "Dana Lee"}, "text": "<at>Dana Lee</at>"});
        assert_eq!(said("<at>Heron</at> tell <at>Dana Lee</at> the date", json!([heron, dana])), "tell Dana Lee the date");
        assert_eq!(said("<at>Heron</at> is 3 < 5 and 7 > 6?", json!([heron])), "is 3 < 5 and 7 > 6?");
        assert_eq!(said("<at>Heron</at> what is &lt;at&gt; and a Vec<u8>?", json!([heron])), "what is <at> and a Vec<u8>?");
        assert_eq!(said("<p><at>Heron</at> fix this:</p><p>if a:<br>&nbsp;&nbsp;b()</p>", json!([heron])), "fix this:\nif a:\n  b()");
    }

    #[tokio::test]
    async fn a_reply_without_network_is_kept_and_not_counted() {
        // Nothing listens on this port, so the sign-in before the send cannot connect.
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        let client = reqwest::Client::new();
        let tokens = Arc::new(Tokens { client: client.clone(), login: format!("http://127.0.0.1:{port}"), app_id: "a".into(), tenant: "t".into(), secret: "s".into(), cached: Mutex::new(None) });
        let store = crate::store::Store::in_memory().unwrap();
        store.kv_set(&service_key("c1"), "http://127.0.0.1:1/").unwrap();
        let teams = Teams { client, tokens, store, service_hosts: vec!["127.0.0.1".into()] };
        assert_eq!(teams.post("c1", None, "Friday.").await, Delivery::Unreached);
    }

    #[test]
    fn a_token_goes_only_to_microsoft_bot_hosts() {
        let hosts = Endpoints::microsoft().service_hosts;
        assert!(service_ok("https://smba.trafficmanager.net/amer/", &hosts));
        assert!(!service_ok("http://smba.trafficmanager.net/amer/", &hosts));
        assert!(!service_ok("https://evil.example.com/", &hosts));
        assert!(!service_ok("https://trafficmanager.net.evil.com/", &hosts));
    }

    #[test]
    fn signalr_addresses_are_built_from_the_connect_answer() {
        assert_eq!(negotiate_address("https://x.service.signalr.net/client/?hub=bothub").unwrap(), "https://x.service.signalr.net/client/negotiate?hub=bothub&negotiateVersion=1");
        let ws = socket_address("https://x.service.signalr.net/client/?hub=bothub", "ct", "tok").unwrap();
        assert!(ws.starts_with("wss://x.service.signalr.net/client/?hub=bothub&id=ct&access_token=tok"), "{ws}");
    }

    #[tokio::test]
    async fn the_preview_flag_is_off_by_default() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        let err = settings(&app).unwrap_err().to_string();
        assert!(err.contains("teams_socket_mode_preview"), "{err}");
    }

    #[tokio::test]
    async fn socket_mode_answers_every_envelope_and_replies_only_to_allowed_people() {
        let (_dir, app, _llm) = app_with(vec![Message::assistant("Friday.")]).await;
        turn_on(&app.store, Some(Surface::Teams)).unwrap();
        let code = crate::bot_channel::pairing_code(&app.store, Surface::Teams).unwrap();
        let owner = crate::channel_pair::Paired { account_id: "APP".into(), chat_id: "a:personal".into(), sender_id: "OWNER".into() };
        crate::channel_pair::try_pair(&app.store, crate::channel_pair::Surface::Teams, &code, &owner).unwrap();
        allow(&app.store, Surface::Teams, Who::Person, "FRIEND").unwrap();
        let fake = Arc::new(Fake::default());
        let base = fake_teams(fake.clone()).await;
        let endpoints = Endpoints { login: base.clone(), connect: format!("{base}/v3/websockets/connect"), regions: vec!["amer".into()], service_hosts: vec!["127.0.0.1".into()] };
        let task = tokio::spawn(run(app.clone(), endpoints, "APP".into(), "TENANT".into(), "CLIENT-SECRET".into()));
        until("both envelopes answered", || fake.results.lock().unwrap().len() >= 2).await;
        until("the reply is posted", || !fake.posts.lock().unwrap().is_empty()).await;
        let results = fake.results.lock().unwrap().clone();
        assert!(results.iter().all(|r| r["result"]["status"] == 200 && r["result"]["protocolVersion"] == 1), "{results:?}");
        assert_eq!(results[0]["result"]["envelopeId"], "env-a1");
        let posts = fake.posts.lock().unwrap().clone();
        assert_eq!(posts.len(), 1, "the stranger gets nothing: {posts:?}");
        assert_eq!(posts[0].0, "19:room@thread.tacv2;messageid=1|a2");
        assert_eq!(posts[0].1["text"], "Friday.");
        assert_eq!(posts[0].1["replyToId"], "a2");
        assert!(fake.handshakes.lock().unwrap()[0].contains("\"protocol\":\"json\""));
        crate::bot_channel::turn_off(&app.store, Some(Surface::Teams)).unwrap();
        tokio::time::timeout(Duration::from_secs(5), task).await.expect("the gateway stops once Teams is off").unwrap().unwrap();
    }

    #[tokio::test]
    async fn messages_that_arrive_with_the_handshake_are_answered_once() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Teams)).unwrap();
        let fake = Arc::new(Fake::default());
        fake.one_frame.store(true, std::sync::atomic::Ordering::SeqCst);
        let base = fake_teams(fake.clone()).await;
        let endpoints = Endpoints { login: base.clone(), connect: format!("{base}/v3/websockets/connect"), regions: vec!["amer".into()], service_hosts: vec!["127.0.0.1".into()] };
        let task = tokio::spawn(run(app.clone(), endpoints, "APP".into(), "TENANT".into(), "CLIENT-SECRET".into()));
        until("both messages answered", || fake.results.lock().unwrap().len() >= 2).await;
        tokio::time::sleep(Duration::from_millis(100)).await;
        let answered: Vec<_> = fake.results.lock().unwrap().iter().map(|r| r["result"]["envelopeId"].clone()).collect();
        assert_eq!(answered, ["env-a1", "env-a2"]);
        task.abort();
    }

    #[tokio::test]
    async fn a_region_whose_socket_failed_opens_a_new_one_instead_of_giving_up() {
        use tokio_tungstenite::tungstenite::protocol::Role;
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Teams)).unwrap();
        let gateway = Gateway::new(app, Surface::Teams, "APP", Arc::new(crate::bot_channel::tests::Recorder::default())).unwrap();
        let (client, server) = tokio::io::duplex(1 << 16);
        let socket = tokio_tungstenite::WebSocketStream::from_raw_socket(Box::new(client) as Box<dyn bot_channel::Io>, Role::Client, None).await;
        let mut opened = Opened { socket, connection_id: "c".into(), expires: tokio::time::Instant::now() + Duration::from_secs(3600), held: String::new() };
        let mut server = tokio_tungstenite::WebSocketStream::from_raw_socket(server, Role::Server, None).await;
        // A call that wants an answer, and then the connection goes away before the answer is sent.
        server.send(record(&json!({"type": 1, "invocationId": "0", "target": "Other", "arguments": []}))).await.unwrap();
        drop(server);
        let result = serve_socket(&gateway, &mut opened, "APP", "TENANT", &[]).await;
        assert!(result.is_err(), "the answer could not be sent: the socket is gone");
        // That is a dropped connection, not a reason to leave this region dead until every region ends.
        assert!(matches!(settle(result, "amer"), Ended::Reconnect));
        assert!(matches!(settle(Ok(Ended::Stop), "amer"), Ended::Stop));
        assert!(matches!(settle(Ok(Ended::Disabled), "amer"), Ended::Disabled), "Teams turning socket mode off is still reported");
    }

    #[tokio::test]
    async fn a_socket_that_dies_right_after_opening_is_retried_with_a_growing_wait() {
        let (_dir, app, _llm) = app_with(vec![]).await;
        turn_on(&app.store, Some(Surface::Teams)).unwrap();
        let fake = Arc::new(Fake::default());
        fake.flap.store(true, std::sync::atomic::Ordering::SeqCst);
        let base = fake_teams(fake.clone()).await;
        let endpoints = Endpoints { login: base.clone(), connect: format!("{base}/v3/websockets/connect"), regions: vec!["amer".into()], service_hosts: vec!["127.0.0.1".into()] };
        let task = tokio::spawn(run(app.clone(), endpoints, "APP".into(), "TENANT".into(), "CLIENT-SECRET".into()));
        tokio::time::sleep(Duration::from_millis(4500)).await;
        task.abort();
        let connects = *fake.connects.lock().unwrap();
        assert!((2..=3).contains(&connects), "1s, then 2s, then 4s between tries, not one a second: {connects} connects in 4.5s");
    }

    #[test]
    fn an_error_never_prints_the_query_of_a_socket_address() {
        let text = redact_urls("could not open wss://x.service.signalr.net/client/?hub=bothub&id=ct&access_token=SECRETTOKEN: refused, see https://login.example/path?code=ABC and access_token=ZZZ");
        assert!(!text.contains("SECRETTOKEN") && !text.contains("code=ABC") && !text.contains("ZZZ"), "{text}");
        assert!(text.contains("wss://x.service.signalr.net/client/") && text.contains("refused"), "{text}");
    }

    #[tokio::test]
    async fn one_region_giving_up_ends_the_bot_so_it_is_started_again() {
        use futures_util::FutureExt;
        let regions = vec![async { Err(anyhow!("Teams turned socket mode off for this bot")) }.boxed(), futures_util::future::pending::<Result<()>>().boxed()];
        let ended = tokio::time::timeout(Duration::from_secs(2), run_all(regions)).await.expect("a region that gave up must not wait for the one that never ends");
        assert!(ended.is_err());
        assert!(run_all(vec![async { Ok(()) }.boxed(), async { Ok(()) }.boxed()]).await.is_ok());
    }

    #[tokio::test]
    async fn a_wrong_secret_is_reported_without_it() {
        let router = Router::new().route("/TENANT/oauth2/v2.0/token", post(|| async { (axum::http::StatusCode::UNAUTHORIZED, Json(json!({"error": "invalid_client", "error_description": "AADSTS7000215 CLIENT-SECRET"}))) }));
        let api = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", api.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(api, router).await.unwrap() });
        let (_dir, app, _llm) = app_with(vec![]).await;
        let endpoints = Endpoints { login: base.clone(), connect: format!("{base}/connect"), regions: vec![], service_hosts: vec![] };
        let text = format!("{:#}", run(app, endpoints, "APP".into(), "TENANT".into(), "CLIENT-SECRET".into()).await.unwrap_err());
        assert!(text.contains("invalid_client") && !text.contains("CLIENT-SECRET"), "{text}");
    }
}

#[cfg(test)]
#[path = "bug_props/teams_bot.rs"]
mod bug_properties;

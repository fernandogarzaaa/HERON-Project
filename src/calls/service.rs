//! The owner's meeting server: Attendee (github.com/attendee-labs/attendee), running on this
//! computer or one the owner runs. It opens the call in a browser and gives Heron the captions and
//! the chat. Heron asks it for no audio or video recording.

use crate::config::Config;
use crate::store::Store;
use anyhow::{bail, Context, Result};
use base64::Engine;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::time::Duration;

pub const DEFAULT_ADDRESS: &str = "http://localhost:8000";
const ADDRESS: &str = "calls:server";
const SECRET: &str = "meeting_server_key";
const TIMEOUT: Duration = Duration::from_secs(30);
/// The most of one answer Heron reads.
const MAX_BODY: usize = 8 * 1024 * 1024;
/// A call that is never closed ends by itself after this long.
const MAX_CALL_SECONDS: u32 = 4 * 60 * 60;

/// A key is kept with the address it was saved for, and is sent nowhere else.
#[derive(Serialize, Deserialize)]
struct SavedKey {
    origin: String,
    key: String,
}

pub fn address(store: &Store) -> String {
    store.kv_get(ADDRESS).filter(|a| !a.is_empty()).unwrap_or_else(|| DEFAULT_ADDRESS.into())
}

fn check_address(raw: &str) -> Result<String> {
    let base = raw.trim().trim_end_matches('/');
    let url = url::Url::parse(base).ok().filter(|u| u.host_str().is_some()).context("The address must be a full URL, such as http://localhost:8000.")?;
    if !(url.scheme() == "https" || (url.scheme() == "http" && crate::accounts::is_loopback(&url))) {
        bail!("The address must start with https://, unless the server runs on this computer.");
    }
    if !url.username().is_empty() || url.password().is_some() || url.query().is_some() || url.fragment().is_some() {
        bail!("Leave keys and options out of the address.");
    }
    Ok(base.into())
}

/// Save where the server is and, when given, its key. An empty key removes the saved one.
pub fn save(cfg: &Config, store: &Store, raw: &str, key: Option<&str>) -> Result<()> {
    let base = check_address(raw)?;
    if let Some(key) = key.map(str::trim) {
        if key.len() > 512 || key.chars().any(|c| c.is_control() || c.is_whitespace()) {
            bail!("That does not look like the server's key.");
        }
        let value = if key.is_empty() {
            String::new()
        } else {
            serde_json::to_string(&SavedKey { origin: crate::accounts::origin(&base).context("the address has no host")?, key: key.into() })?
        };
        if !cfg.vault_available() {
            cfg.store_secret(SECRET, &value)?;
        } else if value.is_empty() {
            cfg.delete_vault_only_secret(SECRET)?;
        } else {
            cfg.store_vault_only_secret(SECRET, &value)?;
        }
    }
    store.kv_set(ADDRESS, &base)
}

/// The script that sets up a server on the owner's computer.
const SETUP: &str = include_str!("../../packaging/meeting-server/setup.sh");

fn setup_dir(cfg: &Config) -> std::path::PathBuf {
    cfg.home.join("meeting-server")
}

/// Put the setup script in Heron's folder, and give the command that runs it.
pub fn write_setup(cfg: &Config) -> Result<String> {
    let dir = setup_dir(cfg);
    std::fs::create_dir_all(&dir)?;
    let path = dir.join("setup.sh");
    std::fs::write(&path, SETUP)?;
    Ok(format!("bash '{}'", path.to_string_lossy().replace('\'', "'\\''")))
}

/// Take over the address and key the script left beside itself, and delete the file.
pub fn adopt_setup(cfg: &Config, store: &Store) -> Result<bool> {
    #[derive(Deserialize)]
    struct Left {
        address: String,
        key: String,
    }
    let path = setup_dir(cfg).join("connect.json");
    let Ok(text) = std::fs::read_to_string(&path) else { return Ok(false) };
    let left: Left = serde_json::from_str(&text).context("the setup script's connect.json could not be read; run the script again with the word key")?;
    save(cfg, store, &left.address, Some(&left.key))?;
    std::fs::remove_file(&path)?;
    Ok(true)
}

fn saved_key(cfg: &Config, base: &str) -> Option<String> {
    let saved: SavedKey = serde_json::from_str(&cfg.secret(SECRET)?).ok()?;
    (Some(saved.origin) == crate::accounts::origin(base) && !saved.key.is_empty()).then_some(saved.key)
}

pub fn has_key(cfg: &Config, store: &Store) -> bool {
    saved_key(cfg, &address(store)).is_some()
}

/// What went wrong, so the call loop can tell a server that is away from one that said no.
#[derive(Debug)]
pub enum Failure {
    /// No answer, or a fault on the server's side. Trying again may work.
    Away(String),
    /// The server answered no.
    Refused(u16, String),
}

impl std::fmt::Display for Failure {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Failure::Away(why) | Failure::Refused(_, why) => f.write_str(why),
        }
    }
}
impl std::error::Error for Failure {}

type Answer<T> = std::result::Result<T, Failure>;

/// What to ask the server for when an agent joins.
pub struct Join<'a> {
    pub link: &'a str,
    pub shown_name: &'a str,
    pub notice: &'a str,
    pub zoom: bool,
    pub call_id: &'a str,
}

/// Where the agent is, as the server sees it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BotState {
    pub state: String,
    /// The last reason the server gave, as its short code.
    pub why: String,
}

/// Something said or written in the call.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Heard {
    /// The same for a line and its later corrections.
    pub key: String,
    pub speaker: String,
    pub text: String,
    pub at_ms: i64,
    pub written: bool,
}

pub struct Service {
    http: reqwest::Client,
    base: String,
    key: String,
}

fn text_of(v: &Value, name: &str) -> String {
    v[name].as_str().unwrap_or_default().trim().to_string()
}

/// The server's own words for what is wrong, short enough to show.
fn complaint(body: &[u8]) -> String {
    fn first(v: &Value) -> Option<String> {
        match v {
            Value::String(s) if !s.trim().is_empty() => Some(s.trim().into()),
            Value::Array(items) => items.iter().find_map(first),
            Value::Object(map) => map.values().find_map(first),
            _ => None,
        }
    }
    let said = serde_json::from_slice::<Value>(body).ok().and_then(|v| first(&v)).unwrap_or_default();
    said.chars().filter(|c| !c.is_control()).take(240).collect()
}

impl Service {
    pub fn open(cfg: &Config, store: &Store) -> Result<Service> {
        let base = check_address(&address(store))?;
        let key = saved_key(cfg, &base).context("Set up your meeting server on the Calls screen first. Heron has no key for it yet.")?;
        let local = url::Url::parse(&base).is_ok_and(|u| crate::accounts::is_loopback(&u));
        let mut http = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).timeout(TIMEOUT);
        if local {
            http = http.no_proxy();
        }
        Ok(Service { http: http.build()?, base, key })
    }

    /// One request. The answer's own time comes with it, for asking later what changed since.
    async fn ask(&self, method: reqwest::Method, path: &str, query: &[(&str, &str)], body: Option<Value>) -> Answer<(Value, Option<String>)> {
        let mut req = self.http.request(method, format!("{}/api/v1/{path}", self.base)).header("Authorization", format!("Token {}", self.key)).query(query);
        if let Some(body) = body {
            req = req.json(&body);
        }
        let away = |e: reqwest::Error| Failure::Away(if e.is_timeout() { "Your meeting server took too long to answer.".into() } else { "Your meeting server is not answering. Is it running?".into() });
        let mut resp = req.send().await.map_err(away)?;
        let status = resp.status().as_u16();
        let since = resp
            .headers()
            .get("date")
            .and_then(|d| d.to_str().ok())
            .and_then(|d| chrono::DateTime::parse_from_rfc2822(d).ok())
            // A few seconds back, so nothing saved while the server was answering is missed.
            .map(|d| (d.with_timezone(&chrono::Utc) - chrono::Duration::seconds(5)).format("%Y-%m-%dT%H:%M:%SZ").to_string());
        let mut bytes = vec![];
        while let Some(chunk) = resp.chunk().await.map_err(away)? {
            if bytes.len() + chunk.len() > MAX_BODY {
                return Err(Failure::Refused(status, "Your meeting server sent more than Heron reads at once.".into()));
            }
            bytes.extend_from_slice(&chunk);
        }
        match status {
            200..=299 => Ok((serde_json::from_slice(&bytes).unwrap_or(Value::Null), since)),
            401 | 403 => Err(Failure::Refused(status, "Your meeting server did not accept the key. Paste it again on the Calls screen.".into())),
            408 | 429 | 500..=599 => Err(Failure::Away(format!("Your meeting server had a problem (error {status})."))),
            _ => {
                let said = complaint(&bytes);
                Err(Failure::Refused(status, if said.is_empty() { format!("Your meeting server refused that (error {status}).") } else { format!("Your meeting server said: {said}") }))
            }
        }
    }

    /// Does the server answer, and does it take the key?
    pub async fn check(&self) -> Answer<()> {
        let (v, _) = self.ask(reqwest::Method::GET, "bots", &[], None).await?;
        if v.get("results").is_none() {
            return Err(Failure::Refused(200, "Something answers at that address, but it is not an Attendee server.".into()));
        }
        Ok(())
    }

    /// Send the agent to the call. Returns the server's name for it.
    pub async fn join(&self, j: &Join<'_>) -> Answer<String> {
        let mut body = json!({
            "meeting_url": j.link,
            "bot_name": j.shown_name,
            "deduplication_key": j.call_id,
            "transcription_settings": {"meeting_closed_captions": {}},
            "recording_settings": {"format": "none"},
            "bot_chat_message": {"to": "everyone", "message": j.notice},
            "automatic_leave_settings": {"max_uptime_seconds": MAX_CALL_SECONDS},
            // Never "humanized", the server's default: that one moves the mouse like a person so the
            // call cannot tell it is a program.
            "google_meet_settings": {"ui_interaction_mode": "robotic"},
        });
        if j.zoom {
            body["zoom_settings"] = json!({"sdk": "web"});
        }
        let (v, _) = self.ask(reqwest::Method::POST, "bots", &[], Some(body)).await?;
        let id = text_of(&v, "id");
        if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '_' || c == '-') {
            return Err(Failure::Refused(200, "Your meeting server did not say who it sent.".into()));
        }
        Ok(id)
    }

    pub async fn state(&self, bot: &str) -> Answer<BotState> {
        let (v, _) = self.ask(reqwest::Method::GET, &format!("bots/{bot}"), &[], None).await?;
        let events = v["events"].as_array().map(Vec::as_slice).unwrap_or_default();
        // Why it may not record is no reason for the call to end, and a call that ended by itself has none.
        let why = events
            .iter()
            .rev()
            .take_while(|e| text_of(e, "type") != "meeting_ended")
            .filter(|e| !text_of(e, "type").contains("permission"))
            .map(|e| text_of(e, "sub_type"))
            .find(|s| !s.is_empty())
            .unwrap_or_default();
        Ok(BotState { state: text_of(&v, "state"), why })
    }

    /// What was said, by speaker. `since` is what the last call gave back; None reads everything.
    pub async fn said(&self, bot: &str, since: Option<&str>) -> Answer<(Vec<Heard>, Option<String>)> {
        let query: Vec<(&str, &str)> = since.map(|s| ("updated_after", s)).into_iter().collect();
        let (v, next) = match self.ask(reqwest::Method::GET, &format!("bots/{bot}/transcript"), &query, None).await {
            // Before anyone is heard there is no transcript to read.
            Err(Failure::Refused(404, _)) => return Ok((vec![], since.map(str::to_string))),
            other => other?,
        };
        let lines = v.as_array().map(Vec::as_slice).unwrap_or_default().iter();
        let lines = lines
            .map(|l| {
                let at_ms = l["timestamp_ms"].as_i64().unwrap_or(0);
                Heard { key: format!("s:{}:{at_ms}", text_of(l, "speaker_uuid")), speaker: text_of(l, "speaker_name"), text: text_of(&l["transcription"], "transcript"), at_ms, written: false }
            })
            .filter(|l| !l.text.is_empty())
            .collect();
        Ok((lines, next))
    }

    /// What was written in the call's chat, as [`Service::said`].
    pub async fn written(&self, bot: &str, since: Option<&str>) -> Answer<(Vec<Heard>, Option<String>)> {
        let mut out = vec![];
        let mut cursor: Option<String> = None;
        let mut next = since.map(str::to_string);
        // Twenty pages is far more than one look brings. The cap stops a server that never ends.
        for page in 0..20 {
            let mut query: Vec<(&str, &str)> = since.map(|s| ("updated_after", s)).into_iter().collect();
            if let Some(c) = &cursor {
                query.push(("cursor", c));
            }
            let (v, answered) = self.ask(reqwest::Method::GET, &format!("bots/{bot}/chat_messages"), &query, None).await?;
            if page == 0 {
                next = answered;
            }
            for m in v["results"].as_array().map(Vec::as_slice).unwrap_or_default() {
                let line = Heard { key: format!("c:{}", text_of(m, "id")), speaker: text_of(m, "sender_name"), text: text_of(m, "text"), at_ms: m["timestamp_ms"].as_i64().unwrap_or(0), written: true };
                if !line.text.is_empty() {
                    out.push(line);
                }
            }
            cursor = v["next"].as_str().and_then(|n| url::Url::parse(n).ok()).and_then(|u| u.query_pairs().find(|(k, _)| k == "cursor").map(|(_, c)| c.into_owned()));
            if cursor.is_none() {
                break;
            }
        }
        Ok((out, next))
    }

    pub async fn write(&self, bot: &str, text: &str) -> Answer<()> {
        self.ask(reqwest::Method::POST, &format!("bots/{bot}/send_chat_message"), &[], Some(json!({"to": "everyone", "message": text}))).await.map(|_| ())
    }

    pub async fn play(&self, bot: &str, audio: &[u8]) -> Answer<()> {
        let data = base64::engine::general_purpose::STANDARD.encode(audio);
        self.ask(reqwest::Method::POST, &format!("bots/{bot}/output_audio"), &[], Some(json!({"type": "audio/mp3", "data": data}))).await.map(|_| ())
    }

    pub async fn leave(&self, bot: &str) -> Answer<()> {
        self.ask(reqwest::Method::POST, &format!("bots/{bot}/leave"), &[], Some(json!({}))).await.map(|_| ())
    }

    /// Delete what the server kept of the call.
    pub async fn forget(&self, bot: &str) -> Answer<()> {
        self.ask(reqwest::Method::POST, &format!("bots/{bot}/delete_data"), &[], Some(json!({}))).await.map(|_| ())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_key_goes_only_to_the_address_it_was_saved_for() {
        let home = tempfile::tempdir().unwrap();
        let cfg = Config { home: home.path().into(), ..Config::default() };
        let store = Store::in_memory().unwrap();
        assert!(!has_key(&cfg, &store));
        save(&cfg, &store, "http://localhost:8000/", Some("secret")).unwrap();
        assert!(has_key(&cfg, &store));
        assert_eq!(address(&store), "http://localhost:8000");
        save(&cfg, &store, "https://calls.example.com", None).unwrap();
        assert!(!has_key(&cfg, &store), "another host does not get the key");
        assert!(Service::open(&cfg, &store).is_err());
        save(&cfg, &store, "http://localhost:8000", None).unwrap();
        assert!(has_key(&cfg, &store));
        save(&cfg, &store, "http://localhost:8000", Some("")).unwrap();
        assert!(!has_key(&cfg, &store));
        for bad in ["", "localhost:8000", "http://192.168.1.20:8000", "http://calls.example.com", "https://me:pw@calls.example.com", "https://calls.example.com?key=1", "file:///tmp/x"] {
            assert!(save(&cfg, &store, bad, None).is_err(), "{bad}");
        }
    }

    #[test]
    fn what_the_setup_script_leaves_is_taken_over_once() {
        let home = tempfile::tempdir().unwrap();
        let cfg = Config { home: home.path().join("it's here"), ..Config::default() };
        let store = Store::in_memory().unwrap();
        let command = write_setup(&cfg).unwrap();
        assert!(command.starts_with("bash '") && command.contains("it'\\''s here"), "{command}");
        assert!(!adopt_setup(&cfg, &store).unwrap());
        let left = cfg.home.join("meeting-server/connect.json");
        std::fs::write(&left, r#"{"address":"http://localhost:8123","key":"abc"}"#).unwrap();
        assert!(adopt_setup(&cfg, &store).unwrap());
        assert!(!left.exists() && has_key(&cfg, &store));
        assert_eq!(address(&store), "http://localhost:8123");
    }

    #[test]
    fn a_complaint_is_short_and_plain() {
        assert_eq!(complaint(br#"{"meeting_url":["Invalid\nlink"]}"#), "Invalidlink");
        assert_eq!(complaint(b"<html>"), "");
        assert_eq!(complaint(format!("{{\"error\":\"{}\"}}", "x".repeat(900)).as_bytes()).len(), 240);
    }

    /// Against a real Attendee server: its address and key in HERON_TEST_ATTENDEE ("http://… key").
    /// With HERON_TEST_ATTENDEE_BOT naming a bot that is in a call where Sam said "hello there" and
    /// wrote "hi", what Heron reads and sends there is checked too. Skipped without them.
    #[tokio::test]
    async fn a_real_attendee_server_understands_heron() {
        let Ok(server) = std::env::var("HERON_TEST_ATTENDEE") else { return };
        let (base, key) = server.split_once(' ').unwrap();
        let service = |key: &str| Service { http: reqwest::Client::builder().no_proxy().build().unwrap(), base: base.into(), key: key.into() };
        assert!(matches!(service("wrong").check().await, Err(Failure::Refused(401 | 403, _))));
        let s = service(key);
        s.check().await.unwrap();
        for (link, zoom) in [("https://meet.google.com/abc-defg-hij", false), ("https://us02web.zoom.us/j/123456789?pwd=abc", true), ("https://teams.live.com/meet/9312345678901?p=abcDEF", false)] {
            let id = uuid::Uuid::new_v4().simple().to_string();
            let notice = crate::calls::notice("Nova");
            let bot = s.join(&Join { link, shown_name: &crate::calls::shown_name("Nova"), notice: &notice, zoom, call_id: &id }).await.unwrap_or_else(|e| panic!("{link}: {e}"));
            assert_eq!(s.state(&bot).await.unwrap().state, "joining");
            assert_eq!(s.said(&bot, None).await.unwrap().0, vec![]);
            assert_eq!(s.written(&bot, None).await.unwrap().0, vec![]);
            assert!(matches!(s.write(&bot, "hello").await, Err(Failure::Refused(400, _))), "not in the call yet");
            s.leave(&bot).await.unwrap();
        }
        assert!(matches!(s.join(&Join { link: "https://meet.google.com/", shown_name: "x", notice: "x", zoom: false, call_id: "x" }).await, Err(Failure::Refused(400, _))));
        assert!(matches!(s.state("bot_nobody").await, Err(Failure::Refused(404, _))));
        let Ok(bot) = std::env::var("HERON_TEST_ATTENDEE_BOT") else { return };
        let (said, since) = s.said(&bot, None).await.unwrap();
        assert_eq!((said[0].speaker.as_str(), said[0].text.as_str(), said[0].at_ms > 0), ("Sam", "hello there", true));
        let since = since.expect("the server says what time it is");
        s.said(&bot, Some(&since)).await.unwrap();
        s.said(&bot, Some("2099-01-01T00:00:00Z")).await.map(|(lines, _)| assert!(lines.is_empty())).unwrap();
        let (written, _) = s.written(&bot, Some("2020-01-01T00:00:00Z")).await.unwrap();
        assert_eq!((written.len(), written[0].speaker.as_str(), written[0].text.as_str()), (60, "Sam", "hi"), "every page is read");
        s.write(&bot, "Hello all.").await.unwrap();
        s.play(&bot, &crate::calls::mpeg::encode(&vec![0.2; 24_000 * 20])).await.unwrap();
        s.leave(&bot).await.unwrap();
        assert_eq!(s.state(&bot).await.unwrap().state, "leaving");
        assert!(matches!(s.forget(&bot).await, Err(Failure::Refused(400, _))), "not while it is leaving");
    }
}

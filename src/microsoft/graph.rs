//! One call to Microsoft Graph as the owner, and the access token it needs.
//!
//! Errors carry Heron's own words and Microsoft's short code, never its text. Nothing that changes
//! something is ever sent twice.

use super::{edit_held, held, vault_key, writes, Account, Held, Part};
use crate::config::Config;
use crate::store::Store;
use anyhow::{anyhow, bail, Context, Result};
use reqwest::Method;
use serde_json::Value;
use std::collections::HashMap;
use std::path::PathBuf;
use std::sync::{LazyLock, Mutex};
use std::time::{Duration, Instant};
use url::Url;

/// Where Microsoft is. Tests put a stand-in server here.
#[derive(Clone)]
pub(super) struct Hosts {
    pub login: String,
    pub graph: String,
}

pub(super) fn hosts(cfg: &Config) -> Hosts {
    #[cfg(test)]
    if let Some(stand_in) = STAND_IN.lock().unwrap().get(&cfg.home) {
        return Hosts { login: stand_in.clone(), graph: format!("{stand_in}/v1.0") };
    }
    let _ = cfg;
    Hosts { login: "https://login.microsoftonline.com".into(), graph: "https://graph.microsoft.com/v1.0".into() }
}

#[cfg(test)]
pub(super) static STAND_IN: LazyLock<Mutex<HashMap<PathBuf, String>>> = LazyLock::new(Default::default);

fn client() -> Result<reqwest::Client> {
    static CLIENT: std::sync::OnceLock<reqwest::Client> = std::sync::OnceLock::new();
    if let Some(client) = CLIENT.get() {
        return Ok(client.clone());
    }
    let client = reqwest::Client::builder().timeout(Duration::from_secs(40)).redirect(reqwest::redirect::Policy::none()).build()?;
    Ok(CLIENT.get_or_init(|| client).clone())
}

/// Access tokens, in memory only, by home and account.
type Access = HashMap<(PathBuf, String), (String, Instant)>;
static ACCESS: LazyLock<Mutex<Access>> = LazyLock::new(Default::default);
/// One renewal at a time: two at once would each spend the same refresh token.
static RENEWING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn access() -> std::sync::MutexGuard<'static, Access> {
    ACCESS.lock().unwrap_or_else(|e| e.into_inner())
}

pub(super) fn forget_access(cfg: &Config, id: &str) {
    access().remove(&(cfg.home.clone(), id.to_string()));
}

/// Microsoft's token endpoint refused: its short code, such as `invalid_grant`.
#[derive(Debug)]
pub(super) struct Refused(pub String);
impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Microsoft refused the sign-in ({}).", self.0)
    }
}
impl std::error::Error for Refused {}

fn code(value: &Value) -> String {
    value.as_str().filter(|c| c.len() <= 64 && c.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'_')).unwrap_or("no reason given").to_string()
}

pub(super) async fn token_request(cfg: &Config, authority: &str, fields: &[(&str, &str)]) -> Result<Value> {
    let url = format!("{}/{authority}/oauth2/v2.0/token", hosts(cfg).login);
    let reply = client()?.post(url).form(fields).send().await.map_err(|_| anyhow!("Microsoft could not be reached. Try again."))?;
    let ok = reply.status().is_success();
    let data: Value = reply.json().await.unwrap_or(Value::Null);
    if !ok {
        return Err(Refused(code(&data["error"])).into());
    }
    if data["access_token"].as_str().is_none_or(str::is_empty) {
        bail!("Microsoft's answer could not be read. Try again.");
    }
    Ok(data)
}

fn signed_out() -> anyhow::Error {
    anyhow!("Microsoft signed Heron out of this account. The user can sign in again under Settings, Connections, Microsoft apps.")
}

async fn token(cfg: &Config, store: &Store, id: &str, spent: Option<&str>) -> Result<String> {
    let _one = RENEWING.lock().await;
    let key = (cfg.home.clone(), id.to_string());
    if let Some((token, until)) = access().get(&key) {
        if *until > Instant::now() && spent != Some(token.as_str()) {
            return Ok(token.clone());
        }
    }
    let Some(was) = held(cfg, id)? else { return Err(signed_out()) };
    let renewed = token_request(cfg, &was.authority, &[("client_id", &was.client_id), ("refresh_token", &was.refresh_token), ("grant_type", "refresh_token")]).await;
    let _guard = writes();
    // A disconnect or a new sign-in during the request wins.
    let same = held(cfg, id)?.as_ref() == Some(&was);
    let renewed = match renewed {
        Err(e) if e.downcast_ref::<Refused>().is_some_and(|r| matches!(r.0.as_str(), "invalid_grant" | "interaction_required" | "invalid_client" | "unauthorized_client")) => {
            if same {
                edit_held(store, id, |a| a.signed_out = true)?;
            }
            return Err(signed_out());
        }
        other => other?,
    };
    if !same {
        bail!("This account was disconnected or changed just now.");
    }
    if let Some(next) = renewed["refresh_token"].as_str().filter(|t| !t.is_empty() && *t != was.refresh_token) {
        cfg.store_vault_only_secret(&vault_key(id), &serde_json::to_string(&Held { refresh_token: next.into(), ..was })?)?;
    }
    let token = renewed["access_token"].as_str().unwrap_or_default().to_string();
    let seconds = renewed["expires_in"].as_u64().unwrap_or(600).saturating_sub(120);
    access().insert(key, (token.clone(), Instant::now() + Duration::from_secs(seconds)));
    Ok(token)
}

pub(super) enum Body {
    Json(Value),
    Html(String),
}

/// One account, for a few calls about one part.
pub(super) struct Graph<'a> {
    pub cfg: &'a Config,
    pub store: &'a Store,
    pub account: &'a Account,
    pub part: Part,
}

impl Graph<'_> {
    /// The address of a resource: each part of it is one segment, whatever characters an id has.
    pub fn url(&self, segments: &[&str], query: &[(&str, &str)]) -> Result<Url> {
        let mut url = Url::parse(&hosts(self.cfg).graph)?;
        for segment in segments {
            if segment.is_empty() || segment.len() > 1024 || matches!(*segment, "." | "..") || segment.chars().any(char::is_control) {
                bail!("That id is not one Heron was given. Look it up again first.");
            }
            url.path_segments_mut().map_err(|_| anyhow!("no address"))?.push(segment);
        }
        if !query.is_empty() {
            url.query_pairs_mut().extend_pairs(query);
        }
        Ok(url)
    }

    pub async fn get(&self, segments: &[&str], query: &[(&str, &str)]) -> Result<Value> {
        self.read(Method::GET, self.url(segments, query)?, None).await
    }

    /// A question that Graph takes as a POST: it changes nothing, so it may be sent again.
    pub async fn search(&self, body: Value) -> Result<Value> {
        self.read(Method::POST, self.url(&["search", "query"], &[])?, Some(body)).await
    }

    async fn read(&self, method: Method, url: Url, body: Option<Value>) -> Result<Value> {
        let reply = self.send(method, url, body.map(Body::Json), true).await?.map_err(|_| anyhow!("Microsoft could not be reached. Try again."))?;
        reply.json().await.context("Microsoft's answer could not be read. Try again.")
    }

    /// Add or change something, once.
    pub async fn change(&self, method: Method, segments: &[&str], query: &[(&str, &str)], body: Body) -> Result<()> {
        const MAYBE: &str = "Microsoft did not answer in time, so this may have been done or not. Have the user look before you try again.";
        self.send(method, self.url(segments, query)?, Some(body), false).await?.map_err(|_| anyhow!(MAYBE))?;
        Ok(())
    }

    /// The bytes of a file. Graph answers with an address that needs no sign-in, and the token is not sent there.
    pub async fn bytes(&self, segments: &[&str], query: &[(&str, &str)], most: usize) -> Result<Vec<u8>> {
        let failed = || anyhow!("The file could not be downloaded. Try again.");
        let mut reply = self.send(Method::GET, self.url(segments, query)?, None, true).await?.map_err(|_| failed())?;
        if reply.status().is_redirection() {
            let to = reply.headers().get(reqwest::header::LOCATION).and_then(|v| v.to_str().ok()).and_then(|v| Url::parse(v).ok()).ok_or_else(failed)?;
            if to.scheme() != "https" && !cfg!(test) {
                return Err(failed());
            }
            // Its text would hold the address, which opens the file to anyone.
            reply = client()?.get(to).send().await.map_err(|_| failed())?;
        }
        if !reply.status().is_success() {
            return Err(failed());
        }
        let mut out = vec![];
        while let Some(piece) = reply.chunk().await.map_err(|_| failed())? {
            if out.len() + piece.len() > most {
                bail!("This file is too big to read here. The user can open it from its link.");
            }
            out.extend_from_slice(&piece);
        }
        Ok(out)
    }

    /// The outer error is a refusal with words of its own. The inner one means no answer came.
    async fn send(&self, method: Method, url: Url, body: Option<Body>, again: bool) -> Result<Result<reqwest::Response, reqwest::Error>> {
        let mut spent: Option<String> = None;
        loop {
            let token = token(self.cfg, self.store, &self.account.id, spent.as_deref()).await?;
            let mut request = client()?.request(method.clone(), url.clone()).bearer_auth(&token).header("Prefer", "outlook.timezone=\"UTC\"");
            request = match &body {
                Some(Body::Json(value)) => request.json(value),
                Some(Body::Html(page)) => request.header(reqwest::header::CONTENT_TYPE, "text/html").body(page.clone()),
                None => request,
            };
            let reply = match request.send().await {
                Ok(reply) => reply,
                Err(e) => return Ok(Err(e)),
            };
            let status = reply.status();
            if status.is_success() || status.is_redirection() {
                return Ok(Ok(reply));
            }
            if status.as_u16() == 401 && again && spent.is_none() {
                spent = Some(token);
                continue;
            }
            let wait = reply.headers().get(reqwest::header::RETRY_AFTER).and_then(|v| v.to_str().ok()).and_then(|v| v.parse::<u64>().ok());
            let why = code(&reply.json::<Value>().await.unwrap_or(Value::Null)["error"]["code"]);
            return Err(match status.as_u16() {
                401 => anyhow!("Microsoft no longer accepts this sign-in ({why}). Nothing was changed. The user can sign in again under Settings, Connections, Microsoft apps."),
                403 => anyhow!("Microsoft does not allow this for {} ({why}). In an organization, an administrator may have to approve Heron, or the account may have no license for it.", self.part.title()),
                404 => anyhow!("Microsoft did not find that ({why}). It may have been moved or deleted."),
                429 => anyhow!("Microsoft asks Heron to wait{}. Nothing was changed.", wait.map(|s| format!(" {s} seconds")).unwrap_or_default()),
                500.. if !again => anyhow!("Microsoft had a problem (HTTP {}), so this may have been done or not. Have the user look before you try again.", status.as_u16()),
                _ => anyhow!("Microsoft could not do that (HTTP {}, {why}).", status.as_u16()),
            });
        }
    }
}

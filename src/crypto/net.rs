//! The one way out for everything here: HTTPS to a fixed list of hosts, no redirects, and no text of a
//! key in an error.

use anyhow::{anyhow, bail, Result};
use serde_json::Value;
use std::sync::OnceLock;
use std::time::Duration;

/// Every host this part of Heron may talk to.
const HOSTS: &[&str] = &[
    "api.coins.xyz", "api.binance.com", "testnet.binance.vision", "api.kraken.com", "api.coinbase.com", "openapi.okx.com", "api.bybit.com",
    "api.jup.ag", "api.dexscreener.com", "mempool.space", "api.mainnet-beta.solana.com",
    "ethereum-rpc.publicnode.com", "mainnet.base.org", "arb1.arbitrum.io", "polygon-bor-rpc.publicnode.com", "bsc-dataseed.bnbchain.org",
];
const MAX_BYTES: usize = 8 * 1024 * 1024;

#[derive(Debug, Clone, Default)]
pub struct Req {
    pub method: &'static str,
    pub url: String,
    pub headers: Vec<(&'static str, String)>,
    /// A JSON or form body, by its content type.
    pub body: Option<(&'static str, String)>,
}

impl Req {
    pub fn get(url: impl Into<String>) -> Req {
        Req { method: "GET", url: url.into(), ..Default::default() }
    }

    pub fn host(&self) -> String {
        url::Url::parse(&self.url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default()
    }
}

/// Why a request gave nothing. For an order it matters whether it may have arrived.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Failed {
    /// The other side answered and said no.
    Refused { status: u16, code: String, message: String },
    /// No clear answer: it may have arrived.
    Unclear,
    /// It never left this computer.
    NotSent,
}

impl std::error::Error for Failed {}
impl std::fmt::Display for Failed {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Failed::Refused { status: 451, .. } => write!(f, "it does not serve your location. Heron does not go around that"),
            Failed::Refused { status: 403, message, .. } if message.is_empty() => write!(f, "it refused the connection. It may not serve your location, and Heron does not go around that"),
            Failed::Refused { status: 429 | 418, .. } => write!(f, "it asks for a pause. Try again in a few minutes"),
            Failed::Refused { message, .. } if !message.is_empty() => write!(f, "it said: {message}"),
            Failed::Refused { status, .. } => write!(f, "it refused the request ({status})"),
            Failed::Unclear => write!(f, "it did not answer clearly. Try again later"),
            Failed::NotSent => write!(f, "it could not be reached"),
        }
    }
}

/// What a stand-in says to a request.
#[cfg(test)]
type Answer = dyn Fn(&Req) -> std::result::Result<(u16, String), Failed> + Send + Sync;

#[derive(Clone)]
pub enum Net {
    Live,
    #[cfg(test)]
    Fake(std::sync::Arc<Answer>),
}

fn client() -> Result<&'static reqwest::Client> {
    static CLIENT: OnceLock<reqwest::Client> = OnceLock::new();
    if let Some(c) = CLIENT.get() {
        return Ok(c);
    }
    let made = reqwest::Client::builder().https_only(true).redirect(reqwest::redirect::Policy::none()).connect_timeout(Duration::from_secs(10)).timeout(Duration::from_secs(20)).user_agent("Heron").build().map_err(|_| anyhow!("Could not set up the connection."))?;
    Ok(CLIENT.get_or_init(|| made))
}

/// What the other side said went wrong, in its own few words, without anything that could be a link.
fn complaint(v: &Value) -> (String, String) {
    let text = |k: &str| v[k].as_str().map(str::to_string).or_else(|| v[k].as_i64().map(|n| n.to_string())).unwrap_or_default();
    let code = [text("code"), text("retCode"), text("error")].into_iter().find(|c| !c.is_empty()).unwrap_or_default();
    let said = [text("msg"), text("retMsg"), text("message"), text("error_details")].into_iter().find(|c| !c.is_empty()).or_else(|| v["error"].as_array().and_then(|a| a.first()?.as_str().map(str::to_string))).unwrap_or_default();
    let clean: String = crate::hidden_text::strip(&said).0.chars().filter(|c| c.is_alphanumeric() || " .,:;-_'()".contains(*c)).take(160).collect();
    (code, if clean.contains("http") || clean.contains("www.") { String::new() } else { clean })
}

#[cfg(test)]
static STAND_INS: std::sync::Mutex<Vec<(std::path::PathBuf, Net)>> = std::sync::Mutex::new(vec![]);

impl Net {
    /// The way out for the Heron that lives in this folder. A test never gets the real one.
    pub fn of(_cfg: &crate::config::Config) -> Net {
        #[cfg(test)]
        return STAND_INS.lock().unwrap().iter().rev().find(|(home, _)| *home == _cfg.home).map(|(_, n)| n.clone()).unwrap_or_else(|| Net::Fake(std::sync::Arc::new(|_| Err(Failed::NotSent))));
        #[cfg(not(test))]
        Net::Live
    }

    #[cfg(test)]
    pub fn stand_in(self, cfg: &crate::config::Config) {
        STAND_INS.lock().unwrap().push((cfg.home.clone(), self));
    }

    /// Wait before asking again. Stand-ins don't.
    pub async fn pause(&self, seconds: u64) {
        if matches!(self, Net::Live) {
            tokio::time::sleep(Duration::from_secs(seconds)).await;
        }
    }

    pub async fn send(&self, req: Req) -> std::result::Result<Value, Failed> {
        let (status, text) = match self {
            Net::Live => live(&req).await?,
            #[cfg(test)]
            Net::Fake(answer) => {
                assert!(HOSTS.contains(&req.host().as_str()), "not on the list: {}", req.url);
                answer(&req)?
            }
        };
        let body = serde_json::from_str::<Value>(&text);
        if status >= 500 {
            return Err(Failed::Unclear);
        }
        if !(200..300).contains(&status) {
            let (code, message) = body.map(|v| complaint(&v)).unwrap_or_default();
            return Err(Failed::Refused { status, code, message });
        }
        let v = body.map_err(|_| Failed::Unclear)?;
        // Some say no with a friendly status.
        let kraken = v["error"].as_array().is_some_and(|e| !e.is_empty());
        let bybit = v["retCode"].as_i64().is_some_and(|c| c != 0);
        let okx = req.host() == "openapi.okx.com" && v["code"].as_str().is_some_and(|c| c != "0");
        if kraken || bybit || okx {
            let (code, message) = complaint(&v);
            return Err(Failed::Refused { status, code, message });
        }
        Ok(v)
    }

    /// [`Net::send`], with the name of who was asked before the reason.
    pub async fn ask(&self, who: &str, req: Req) -> Result<Value> {
        self.send(req).await.map_err(|why| anyhow!("{who}: {why}."))
    }
}

async fn live(req: &Req) -> std::result::Result<(u16, String), Failed> {
    if !allowed(&req.url) {
        return Err(Failed::NotSent);
    }
    if req.host() == "api.jup.ag" {
        // Jupiter answers without a key one request every two seconds.
        static LAST: tokio::sync::Mutex<Option<tokio::time::Instant>> = tokio::sync::Mutex::const_new(None);
        let mut last = LAST.lock().await;
        if let Some(at) = *last {
            tokio::time::sleep_until(at + Duration::from_millis(2100)).await;
        }
        *last = Some(tokio::time::Instant::now());
    }
    let method = reqwest::Method::from_bytes(req.method.as_bytes()).map_err(|_| Failed::NotSent)?;
    let mut out = client().map_err(|_| Failed::NotSent)?.request(method, &req.url).header("accept", "application/json");
    for (name, value) in &req.headers {
        let mut value = reqwest::header::HeaderValue::from_str(value).map_err(|_| Failed::NotSent)?;
        value.set_sensitive(true);
        out = out.header(*name, value);
    }
    if let Some((kind, body)) = &req.body {
        out = out.header("content-type", *kind).body(body.clone());
    }
    let mut answer = out.send().await.map_err(|e| if e.is_connect() || e.is_builder() { Failed::NotSent } else { Failed::Unclear })?;
    let status = answer.status().as_u16();
    let mut bytes = vec![];
    while let Some(chunk) = answer.chunk().await.map_err(|_| Failed::Unclear)? {
        bytes.extend_from_slice(&chunk);
        if bytes.len() > MAX_BYTES {
            return Err(Failed::Unclear);
        }
    }
    Ok((status, String::from_utf8_lossy(&bytes).into_owned()))
}

fn allowed(url: &str) -> bool {
    url::Url::parse(url).is_ok_and(|u| u.scheme() == "https" && u.port().is_none() && u.username().is_empty() && u.host_str().is_some_and(|h| HOSTS.contains(&h)))
}

/// A number, whichever way the other side wrote it.
pub fn dec(v: &Value) -> Result<super::Dec> {
    let text = match v {
        Value::String(s) => s.trim().to_string(),
        Value::Number(n) => n.to_string(),
        _ => bail!("a number is missing in the answer"),
    };
    text.parse().or_else(|_| super::Dec::from_scientific(&text)).map_err(|_| anyhow!("a number in the answer could not be read"))
}

pub fn whole(v: &Value) -> i64 {
    v.as_i64().or_else(|| v.as_str()?.parse().ok()).or_else(|| v.as_f64().map(|f| f as i64)).unwrap_or(0)
}

#[cfg(test)]
#[test]
fn only_listed_hosts_over_https() {
    assert!(allowed("https://api.coins.xyz/openapi/v1/account?x=1"));
    for bad in ["http://api.coins.xyz/", "https://api.coins.xyz.evil.test/", "https://u@api.coins.xyz/", "https://api.coins.xyz:8443/", "https://127.0.0.1/"] {
        assert!(!allowed(bad), "{bad}");
    }
}

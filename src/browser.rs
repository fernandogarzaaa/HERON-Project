//! Browser control: Heron drives a real browser that is already on the computer (Chrome, Edge,
//! Chromium or Brave) to read pages that need JavaScript and to click and fill in forms.
//!
//! How it is kept safe:
//! - The browser runs with its own profile in the Heron folder, never the user's own one, so it has
//!   none of their logins or cookies unless they sign in there themselves.
//! - Everything a page says is outside content, like a fetched page or an email.
//! - Opening an address the conversation already had is reading, like `web_fetch`: once outside
//!   content is in the conversation, only those addresses may be opened without asking.
//! - A click or a keystroke is an action. Once outside content is present, every one of them asks,
//!   in every mode, including a link to an address that was already there. A button or a field also
//!   asks in "ask" mode before that.
//! - Each conversation has a tab of its own, and the numbers of what is on its page are its own too. A
//!   click or a text lands on the page of the conversation that asked, whatever the others do.
//! - Internal addresses are refused before navigating and again after any redirect; downloads are off.
//!
//! The browser is spoken to over the Chrome DevTools Protocol on a local WebSocket.

pub mod page_check;
mod sign_in;

use crate::config::Config;
use crate::permissions::{check_url, url_host_obviously_local, Effect};
use crate::tools::{arg_str, opt_i64, schema, FnTool, ToolCtx};
use anyhow::{anyhow, bail, Context, Result};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::net::IpAddr;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use tokio::sync::{mpsc, oneshot};
use tokio_tungstenite::tungstenite::Message as Frame;

/// Close the browser after this long without use.
const IDLE: Duration = Duration::from_secs(600);
const CALL_TIMEOUT: Duration = Duration::from_secs(25);
const MAX_ELEMENTS: usize = 80;
/// How far apart the numbers of two tabs start, so that no number means two things.
const NUMBERS: i64 = 100;
/// The most tabs kept open. Past that, the one used longest ago is closed.
const MAX_TABS: usize = 8;

/// The browser program to use, if there is one. `agent.browser` (or HERON_BROWSER) may name a program,
/// or be "off" to switch browser control off.
pub fn find(cfg: &Config) -> Option<PathBuf> {
    let chosen = std::env::var("HERON_BROWSER").ok().filter(|s| !s.trim().is_empty()).unwrap_or_else(|| cfg.agent.browser.clone());
    let chosen = chosen.trim();
    if chosen.eq_ignore_ascii_case("off") {
        return None;
    }
    if !chosen.is_empty() {
        let path = PathBuf::from(chosen);
        return if path.is_file() { Some(path) } else { on_path(chosen) };
    }
    let mut places: Vec<PathBuf> = vec![];
    if cfg!(target_os = "macos") {
        for app in ["Google Chrome", "Microsoft Edge", "Brave Browser", "Chromium"] {
            places.push(PathBuf::from(format!("/Applications/{app}.app/Contents/MacOS/{app}")));
            if let Some(home) = dirs::home_dir() {
                places.push(home.join(format!("Applications/{app}.app/Contents/MacOS/{app}")));
            }
        }
    } else if cfg!(windows) {
        for root in ["ProgramFiles", "ProgramFiles(x86)", "LocalAppData"].iter().filter_map(std::env::var_os) {
            for tail in [r"Google\Chrome\Application\chrome.exe", r"Microsoft\Edge\Application\msedge.exe", r"BraveSoftware\Brave-Browser\Application\brave.exe", r"Chromium\Application\chrome.exe"] {
                places.push(Path::new(&root).join(tail));
            }
        }
    } else {
        for name in ["google-chrome", "google-chrome-stable", "chromium", "chromium-browser", "microsoft-edge", "microsoft-edge-stable", "brave-browser"] {
            if let Some(p) = on_path(name) {
                places.push(p);
            }
        }
    }
    places.into_iter().find(|p| p.is_file())
}

fn on_path(name: &str) -> Option<PathBuf> {
    let path = std::env::var_os("PATH")?;
    std::env::split_paths(&path).map(|dir| dir.join(name)).find(|p| p.is_file())
}

// ---------------- the connection ----------------

type Waiting = Arc<Mutex<HashMap<u64, oneshot::Sender<std::result::Result<Value, String>>>>>;

type Events = Arc<Mutex<Option<mpsc::UnboundedSender<Value>>>>;

/// The computer that answered with a tab's page: its address and port.
type Landed = Arc<Mutex<HashMap<String, (IpAddr, u16)>>>;

struct Conn {
    out: mpsc::UnboundedSender<String>,
    waiting: Waiting,
    next: AtomicU64,
    /// The page (tab) all commands go to, once attached.
    page: Mutex<String>,
    /// Where the page's events go, once somebody listens.
    events: Events,
    /// Who answered with the page in each tab, by the tab's `page`.
    landed: Landed,
    /// The connection ended, so no call will be answered.
    ended: Arc<AtomicBool>,
}

/// From a `Network.responseReceived` event for a tab's own page (not a frame in it): the tab, and who
/// answered. None for who answered when the browser had the page already.
fn landing(event: &Value) -> Option<(String, Option<(IpAddr, u16)>)> {
    let p = &event["params"];
    // A page's own document is the one request whose id is the id of its load.
    if event["method"] != "Network.responseReceived" || p["type"] != "Document" || p["requestId"] != p["loaderId"] {
        return None;
    }
    let ip = p["response"]["remoteIPAddress"].as_str().and_then(|ip| ip.trim_matches(['[', ']']).parse().ok());
    let port = p["response"]["remotePort"].as_u64().and_then(|port| u16::try_from(port).ok());
    Some((event["sessionId"].as_str()?.to_string(), ip.zip(port)))
}

impl Conn {
    async fn connect(ws_url: &str) -> Result<Arc<Conn>> {
        let (socket, _) = tokio::time::timeout(Duration::from_secs(10), tokio_tungstenite::connect_async(ws_url)).await.map_err(|_| anyhow!("timed out"))??;
        let (mut write, mut read) = socket.split();
        let (out, mut outbox) = mpsc::unbounded_channel::<String>();
        let waiting: Waiting = Default::default();
        tokio::spawn(async move {
            while let Some(text) = outbox.recv().await {
                if write.send(Frame::text(text)).await.is_err() {
                    break;
                }
            }
        });
        let (routes, replies) = (waiting.clone(), out.clone());
        let events: Events = Default::default();
        let listeners = events.clone();
        let (landed, ended): (Landed, Arc<AtomicBool>) = Default::default();
        let (landings, over) = (landed.clone(), ended.clone());
        tokio::spawn(async move {
            while let Some(Ok(frame)) = read.next().await {
                let Frame::Text(text) = frame else { continue };
                let Ok(v) = serde_json::from_str::<Value>(text.as_str()) else { continue };
                if let Some(id) = v.get("id").and_then(|i| i.as_u64()) {
                    if let Some(tx) = routes.lock().unwrap().remove(&id) {
                        let _ = tx.send(match v.get("error") {
                            Some(e) => Err(e.get("message").and_then(|m| m.as_str()).unwrap_or("browser error").to_string()),
                            None => Ok(v.get("result").cloned().unwrap_or(Value::Null)),
                        });
                    }
                } else if v.get("method").and_then(|m| m.as_str()) == Some("Page.javascriptDialogOpening") {
                    // An alert or confirm box would freeze the page until answered. Decline it.
                    let mut dismiss = json!({"id": u64::MAX / 2, "method": "Page.handleJavaScriptDialog", "params": {"accept": false}});
                    if let Some(s) = v.get("sessionId") {
                        dismiss["sessionId"] = s.clone();
                    }
                    let _ = replies.send(dismiss.to_string());
                }
                if v.get("id").is_none() {
                    if let Some((tab, from)) = landing(&v) {
                        let mut landings = landings.lock().unwrap();
                        match from {
                            Some(from) => landings.insert(tab, from),
                            None => landings.remove(&tab),
                        };
                    }
                    if let Some(tx) = &*listeners.lock().unwrap() {
                        let _ = tx.send(v);
                    }
                }
            }
            // The browser went away: nobody will answer what is still waiting, or what is asked later.
            over.store(true, Ordering::SeqCst);
            for (_, tx) in routes.lock().unwrap().drain() {
                let _ = tx.send(Err("the browser closed".into()));
            }
        });
        Ok(Arc::new(Conn { out, waiting, next: AtomicU64::new(1), page: Default::default(), events, landed, ended }))
    }

    async fn call(&self, method: &str, params: Value) -> Result<Value> {
        let id = self.next.fetch_add(1, Ordering::Relaxed);
        let mut msg = json!({"id": id, "method": method, "params": params});
        let page = self.page.lock().unwrap().clone();
        if !page.is_empty() && !method.starts_with("Target.") && !method.starts_with("Browser.") {
            msg["sessionId"] = Value::String(page);
        }
        let (tx, rx) = oneshot::channel();
        self.waiting.lock().unwrap().insert(id, tx);
        if self.ended.load(Ordering::SeqCst) {
            self.waiting.lock().unwrap().remove(&id);
            bail!("the browser closed");
        }
        self.out.send(msg.to_string()).map_err(|_| anyhow!("the browser closed"))?;
        match tokio::time::timeout(CALL_TIMEOUT, rx).await {
            Ok(Ok(Ok(v))) => Ok(v),
            Ok(Ok(Err(e))) => bail!("{e}"),
            Ok(Err(_)) => bail!("the browser closed"),
            Err(_) => {
                self.waiting.lock().unwrap().remove(&id);
                bail!("the browser did not answer in time")
            }
        }
    }

    /// Run a script in the page and return its value.
    async fn eval(&self, script: &str) -> Result<Value> {
        let r = self.call("Runtime.evaluate", json!({"expression": script, "returnByValue": true, "awaitPromise": true})).await?;
        if let Some(problem) = r.get("exceptionDetails") {
            bail!("the page reported an error: {}", crate::util::preview(problem["exception"]["description"].as_str().unwrap_or("script failed"), 200));
        }
        Ok(r["result"]["value"].clone())
    }

    async fn click_at(&self, x: f64, y: f64) -> Result<()> {
        self.call("Input.dispatchMouseEvent", json!({"type": "mouseMoved", "x": x, "y": y})).await?;
        self.call("Input.dispatchMouseEvent", json!({"type": "mousePressed", "x": x, "y": y, "button": "left", "clickCount": 1})).await?;
        self.call("Input.dispatchMouseEvent", json!({"type": "mouseReleased", "x": x, "y": y, "button": "left", "clickCount": 1})).await?;
        Ok(())
    }

    async fn press_enter(&self) -> Result<()> {
        let enter = json!({"key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13, "nativeVirtualKeyCode": 13});
        let mut down = enter.clone();
        down["type"] = "keyDown".into();
        down["text"] = "\r".into();
        self.call("Input.dispatchKeyEvent", down).await?;
        let mut up = enter;
        up["type"] = "keyUp".into();
        self.call("Input.dispatchKeyEvent", up).await?;
        Ok(())
    }
}

// ---------------- the running browser ----------------

#[derive(Clone, Debug)]
struct Element {
    id: i64,
    kind: String,
    label: String,
    href: String,
    /// The field's autocomplete token, such as `current-password` or `cc-number`. Not shown to the model.
    auto: String,
    /// The origin of the page it was on, such as `https://shop.example`. Empty when that is no web page.
    page: String,
}

/// One conversation's page.
struct Tab {
    target_id: String,
    /// The address of its commands, as the browser names it.
    page: String,
    opened: bool,
    used: Instant,
    /// Its items are numbered from here.
    numbers: i64,
    /// The address Heron last opened in it, which a sign-in on another site comes back to.
    asked: String,
}

struct Live {
    conn: Arc<Conn>,
    /// The browser process, when this Heron started it (not when it found one already running).
    child: Option<tokio::process::Child>,
    used: Instant,
    /// Heron's home folder, where the owner's saved login list is.
    home: PathBuf,
    /// A headless browser has no window to show. Handing it to the owner needs a new process.
    headless: bool,
    /// The tab the commands go to, and the conversation it belongs to. None until one uses it.
    tab: Tab,
    conversation: Option<String>,
    /// The tabs of the other conversations.
    others: HashMap<String, Tab>,
}

impl Live {
    /// Whether the browser can still answer. The owner may have quit it.
    fn alive(&mut self) -> bool {
        !self.conn.ended.load(Ordering::SeqCst) && !self.child.as_mut().is_some_and(|c| matches!(c.try_wait(), Ok(Some(_))))
    }

    /// [`Live::turn_to`], with a new tab when the owner closed the one the commands go to.
    async fn ready_for(&mut self, conversation: &str) -> Result<()> {
        if !self.has_tab(&self.tab.target_id).await? {
            forget_numbers(self.tab.numbers);
            self.tab = open_tab(&self.conn, self.conversation.as_deref() != Some(conversation)).await?;
        }
        self.turn_to(conversation).await
    }

    /// Make `conversation`'s tab the one the commands go to.
    async fn turn_to(&mut self, conversation: &str) -> Result<()> {
        if self.conversation.as_deref() == Some(conversation) {
            return Ok(());
        }
        let Some(before) = self.conversation.clone() else {
            self.conversation = Some(conversation.to_string());
            return Ok(());
        };
        let mut next = None;
        if let Some(tab) = self.others.remove(conversation) {
            // The page may have closed itself, or the owner may have closed it.
            if self.has_tab(&tab.target_id).await? {
                next = Some(tab);
            } else {
                forget_numbers(tab.numbers);
            }
        }
        let next = match next {
            Some(tab) => tab,
            None => open_tab(&self.conn, true).await?,
        };
        *self.conn.page.lock().unwrap() = next.page.clone();
        let mut left = std::mem::replace(&mut self.tab, next);
        left.used = Instant::now();
        self.others.insert(before, left);
        self.conversation = Some(conversation.to_string());
        while self.others.len() >= MAX_TABS {
            let Some(oldest) = self.others.iter().min_by_key(|(_, tab)| tab.used).map(|(name, _)| name.clone()) else { break };
            if let Some(tab) = self.others.remove(&oldest) {
                forget_numbers(tab.numbers);
                let _ = self.conn.call("Target.closeTarget", json!({"targetId": tab.target_id})).await;
            }
        }
        Ok(())
    }

    async fn has_tab(&self, target_id: &str) -> Result<bool> {
        let open = self.conn.call("Target.getTargets", json!({})).await?;
        Ok(open["targetInfos"].as_array().is_some_and(|all| all.iter().any(|t| t["targetId"] == target_id)))
    }
}

/// Open a tab and send the commands there from now on.
async fn open_tab(conn: &Conn, background: bool) -> Result<Tab> {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let target = conn.call("Target.createTarget", json!({"url": "about:blank", "background": background})).await?;
    let target_id = target["targetId"].as_str().ok_or_else(|| anyhow!("the browser did not open a page"))?.to_string();
    let attached = conn.call("Target.attachToTarget", json!({"targetId": &target_id, "flatten": true})).await?;
    let page = attached["sessionId"].as_str().filter(|p| !p.is_empty()).ok_or_else(|| anyhow!("the browser did not open a page"))?.to_string();
    let before = std::mem::replace(&mut *conn.page.lock().unwrap(), page.clone());
    for (method, params) in [("Page.enable", json!({})), ("Runtime.enable", json!({})), ("Network.enable", json!({}))] {
        if let Err(e) = conn.call(method, params).await {
            *conn.page.lock().unwrap() = before;
            return Err(e);
        }
    }
    // A page behind another tab goes on as if it were in front.
    let _ = conn.call("Emulation.setFocusEmulationEnabled", json!({"enabled": true})).await;
    Ok(Tab { target_id, page, opened: false, used: Instant::now(), numbers: NEXT.fetch_add(1, Ordering::SeqCst) as i64 * NUMBERS, asked: String::new() })
}

/// Fingerprints of secrets the broker has typed, so a page that shows one again has it redacted.
fn typed_secrets() -> &'static Mutex<crate::login_broker::Fingerprints> {
    static TYPED: OnceLock<Mutex<crate::login_broker::Fingerprints>> = OnceLock::new();
    TYPED.get_or_init(Default::default)
}

fn scrub(text: &str) -> String {
    typed_secrets().lock().unwrap_or_else(|e| e.into_inner()).redact(text)
}

/// An address as it may be shown: a form sent with GET carries what was typed in its query.
fn scrub_url(url: &str) -> String {
    typed_secrets().lock().unwrap_or_else(|e| e.into_inner()).redact_url(url)
}

/// Redact, then cut. Cutting first could leave part of a secret that no longer matches.
fn scrub_short(text: &str, max: usize) -> String {
    scrub(text).split_whitespace().collect::<Vec<_>>().join(" ").chars().take(max).collect()
}

fn live() -> &'static tokio::sync::Mutex<Option<Live>> {
    static LIVE: OnceLock<tokio::sync::Mutex<Option<Live>>> = OnceLock::new();
    LIVE.get_or_init(Default::default)
}

/// What was on each open page at the last look, for describing a click before it happens.
fn last_seen() -> &'static Mutex<Vec<Element>> {
    static SEEN: OnceLock<Mutex<Vec<Element>>> = OnceLock::new();
    SEEN.get_or_init(Default::default)
}

/// Forget what was on the page whose items are numbered from `numbers`.
fn forget_numbers(numbers: i64) {
    last_seen().lock().unwrap().retain(|e| !(numbers + 1..=numbers + NUMBERS).contains(&e.id));
}

fn element(args: &Value) -> Option<Element> {
    let id = args.get("id").and_then(|i| i.as_i64())?;
    last_seen().lock().unwrap().iter().find(|e| e.id == id).cloned()
}

/// The https website a click happens on: the page's. `None` for a link that leads to another one.
pub(crate) fn site_of_click(args: &Value) -> Option<crate::login_broker::Origin> {
    let parse = |address: &str| crate::login_broker::Origin::parse(address).ok();
    let site = parse(&element(args)?.page)?;
    match link_target(args) {
        Some(href) if parse(&href).as_ref() != Some(&site) => None,
        _ => Some(site),
    }
}

/// What a click was decided on, so that one on something else since then is refused.
pub(crate) fn click_target(args: &Value) -> String {
    element(args).map(|e| format!("{}\n{}\n{}\n{}", e.page, e.kind, e.label, e.href)).unwrap_or_default()
}

/// The origin of a web page's address. Empty for anything else.
fn page_origin(address: &str) -> String {
    url::Url::parse(address).ok().filter(|u| matches!(u.scheme(), "http" | "https")).map(|u| u.origin().ascii_serialization()).unwrap_or_default()
}

/// If this click is on a plain link, the address it leads to. Following a link is reading a page.
pub fn link_target(args: &Value) -> Option<String> {
    element(args).filter(|e| e.kind == "link" && (e.href.starts_with("http://") || e.href.starts_with("https://"))).map(|e| e.href)
}

fn profile_dir(cfg: &Config) -> PathBuf {
    cfg.home.join("browser")
}

/// Where a browser already using Heron's profile is listening, if one is.
fn listening(profile: &Path) -> Option<String> {
    let text = std::fs::read_to_string(profile.join("DevToolsActivePort")).ok()?;
    let mut lines = text.lines();
    let port: u16 = lines.next()?.trim().parse().ok()?;
    let path = lines.next()?.trim();
    Some(format!("ws://127.0.0.1:{port}{path}"))
}

async fn start(cfg: &Config) -> Result<Live> {
    let program = find(cfg).ok_or_else(|| anyhow!("no browser was found on this computer. Install Chrome, Edge, Chromium or Brave, or set `browser` under [agent] in the config file to the program's path"))?;
    let profile = profile_dir(cfg);
    std::fs::create_dir_all(&profile)?;
    // A browser from an earlier run may still be open with this profile (it does not allow a second
    // one). Use it rather than fail; if it has gone, its leftover note is removed.
    if let Some(url) = listening(&profile) {
        if let Ok(conn) = Conn::connect(&url).await {
            return attach(conn, None, cfg.home.clone()).await;
        }
        let _ = std::fs::remove_file(profile.join("DevToolsActivePort"));
    }
    let window = window_for(cfg, owner_has_window());
    let (conn, child) = launch(&program, &profile, window == Window::Headless, &[]).await?;
    let live = attach(conn, Some(child), cfg.home.clone()).await?;
    if window == Window::Minimized {
        let _ = set_window_state(&live, "minimized").await;
    }
    Ok(live)
}

/// Start a browser with its own profile folder and connect to it.
async fn launch(program: &Path, profile: &Path, headless: bool, extra: &[String]) -> Result<(Arc<Conn>, tokio::process::Child)> {
    let mut cmd = tokio::process::Command::new(program);
    cmd.arg("--remote-debugging-port=0")
        .arg(format!("--user-data-dir={}", profile.display()))
        .args(["--no-first-run", "--no-default-browser-check", "--disable-sync", "--mute-audio", "--window-size=1280,900", "--disable-features=Translate,MediaRouter"]);
    cmd.args(extra);
    if headless {
        cmd.arg("--headless=new");
    }
    #[cfg(unix)]
    if is_root() {
        cmd.arg("--no-sandbox"); // the browser refuses to start as root otherwise
    }
    cmd.arg("about:blank").stdin(std::process::Stdio::null()).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).kill_on_drop(true);
    let mut child = cmd.spawn().with_context(|| format!("could not start {}", program.display()))?;
    let began = Instant::now();
    // The port file can appear before the socket accepts a connection. One attempt then
    // reports a timeout even though the browser is still starting, which Windows CI hits.
    let conn = loop {
        if began.elapsed() > Duration::from_secs(60) {
            let _ = child.kill().await;
            bail!("the browser ({}) did not start in time", program.display());
        }
        if let Ok(Some(status)) = child.try_wait() {
            bail!("the browser ({}) closed straight away ({status})", program.display());
        }
        if let Some(url) = listening(profile) {
            match Conn::connect(&url).await {
                Ok(conn) => break conn,
                Err(_) => tokio::time::sleep(Duration::from_millis(200)).await,
            }
        } else {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    };
    Ok((conn, child))
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Window {
    Headless,
    Minimized,
    Shown,
}

/// How a new browser starts: shown when the owner has it or asked to see it, a minimized window
/// when the owner wants handoffs to keep the same browser, headless otherwise.
fn window_for(cfg: &Config, owner: bool) -> Window {
    if owner || cfg.agent.browser_visible {
        Window::Shown
    } else if cfg.agent.browser_minimized {
        Window::Minimized
    } else {
        Window::Headless
    }
}

async fn set_window_state(b: &Live, state: &str) -> Result<()> {
    let win = b.conn.call("Browser.getWindowForTarget", json!({"targetId": &b.tab.target_id})).await?;
    let id = win["windowId"].as_i64().ok_or_else(|| anyhow!("the browser has no window"))?;
    if state != "normal" {
        // A minimized or maximized window must pass through normal first on some platforms.
        let _ = b.conn.call("Browser.setWindowBounds", json!({"windowId": id, "bounds": {"windowState": "normal"}})).await;
    }
    b.conn.call("Browser.setWindowBounds", json!({"windowId": id, "bounds": {"windowState": state}})).await?;
    Ok(())
}

/// The browser's cookies, session-only ones included. Kept in memory only, to carry a session
/// across a restart; never logged or shown.
async fn cookies_of(b: &Live) -> Option<Value> {
    b.conn.call("Network.getAllCookies", json!({})).await.ok().map(|r| r["cookies"].clone())
}

/// The cookies as `Network.setCookies` takes them. Session cookies stay session cookies.
pub(crate) fn cookie_params(cookies: &Value) -> Value {
    let mut out = vec![];
    for c in cookies.as_array().into_iter().flatten() {
        let (Some(name), Some(value), Some(domain)) = (c["name"].as_str(), c["value"].as_str(), c["domain"].as_str()) else { continue };
        let mut p = json!({"name": name, "value": value, "domain": domain, "path": c["path"].as_str().unwrap_or("/"), "secure": c["secure"].as_bool().unwrap_or(false), "httpOnly": c["httpOnly"].as_bool().unwrap_or(false)});
        for key in ["sameSite", "priority", "sourceScheme", "sourcePort", "partitionKey"] {
            if !c[key].is_null() {
                p[key] = c[key].clone();
            }
        }
        if !c["session"].as_bool().unwrap_or(false) {
            if let Some(exp) = c["expires"].as_f64().filter(|e| *e > 0.0) {
                p["expires"] = json!(exp);
            }
        }
        out.push(p);
    }
    Value::Array(out)
}

#[cfg(unix)]
fn is_root() -> bool {
    unsafe { libc::geteuid() == 0 }
}

async fn attach(conn: Arc<Conn>, child: Option<tokio::process::Child>, home: PathBuf) -> Result<Live> {
    let tab = open_tab(&conn, false).await?;
    // Nothing is saved to disk on a page's say-so.
    let _ = conn.call("Browser.setDownloadBehavior", json!({"behavior": "deny"})).await;
    let version = conn.call("Browser.getVersion", json!({})).await.unwrap_or_default();
    let headless = version["userAgent"].as_str().unwrap_or("").contains("HeadlessChrome") || version["product"].as_str().unwrap_or("").contains("Headless");
    Ok(Live { conn, child, used: Instant::now(), home, headless, tab, conversation: None, others: HashMap::new() })
}

/// Close the browser (when Heron exits, or after it has been idle).
pub async fn shutdown() {
    if let Some(mut b) = live().lock().await.take() {
        let _ = tokio::time::timeout(Duration::from_secs(3), b.conn.call("Browser.close", json!({}))).await;
        if let Some(child) = b.child.as_mut() {
            let _ = tokio::time::timeout(Duration::from_secs(3), child.wait()).await;
            let _ = child.kill().await;
        }
    }
    last_seen().lock().unwrap().clear();
}

/// Stop the browser at once, from code that is not async (the desktop window closing).
pub fn kill_now() {
    if let Ok(mut guard) = live().try_lock() {
        if let Some(child) = guard.as_mut().and_then(|b| b.child.as_mut()) {
            let _ = child.start_kill();
        }
        *guard = None;
    }
}

/// When the window comes back to Heron by itself: the run that asked the owner stopped waiting, so nobody
/// is left who would notice that they are done.
static OWNER_UNTIL: Mutex<Option<Instant>> = Mutex::new(None);
/// How long the owner keeps the window after that.
const OWNER_GRACE: Duration = Duration::from_secs(10 * 60);

/// The owner has the window. Heron must not click, type, or navigate until they hand it back.
static OWNER_WINDOW: AtomicBool = AtomicBool::new(false);

pub fn owner_has_window() -> bool {
    if OWNER_UNTIL.lock().unwrap().is_some_and(|until| Instant::now() >= until) {
        mark_owner_window(false);
    }
    OWNER_WINDOW.load(Ordering::SeqCst)
}

/// True while the owner holds the window. Browser tools stop. The flag is cleared by handing it back.
pub fn refuse_while_owner() -> Result<()> {
    if owner_has_window() {
        bail!("The owner has the browser window. Heron is not driving it.");
    }
    Ok(())
}

fn mark_owner_window(on: bool) {
    *OWNER_UNTIL.lock().unwrap() = None;
    OWNER_WINDOW.store(on, Ordering::SeqCst);
}

/// Stop driving and show the owner the browser, on the page that was open. The caller pauses the run.
///
/// A browser with a window is shown as it is: same process, same tabs, same half-finished sign-in.
/// A headless one has no window, so a visible one is started on the same profile, and the cookies
/// (session-only ones too) and the address are carried over.
pub async fn hand_to_owner(cfg: &Config) -> Result<String> {
    hand_over(cfg, None).await
}

/// [`hand_to_owner`], with the page of `conversation` when one asks for it.
async fn hand_over(cfg: &Config, conversation: Option<&str>) -> Result<String> {
    mark_owner_window(true);
    match show_or_restart(cfg, conversation).await {
        Ok(url) => Ok(url),
        Err(e) => {
            mark_owner_window(false);
            Err(e)
        }
    }
}

async fn show_or_restart(cfg: &Config, conversation: Option<&str>) -> Result<String> {
    {
        let mut guard = live().lock().await;
        if let Some(b) = still_open(&mut guard) {
            if let Some(conversation) = conversation {
                b.ready_for(conversation).await?;
            }
            if !b.headless {
                let url = current_url(b).await;
                set_window_state(b, "normal").await?;
                let _ = b.conn.call("Target.activateTarget", json!({"targetId": &b.tab.target_id})).await;
                let _ = b.conn.call("Page.bringToFront", json!({})).await;
                return Ok(url.unwrap_or_else(|| "about:blank".into()));
            }
        }
    }
    restart_keeping_session(cfg).await
}

async fn current_url(b: &Live) -> Option<String> {
    b.conn.eval("location.href").await.ok().and_then(|v| v.as_str().filter(|s| !s.is_empty()).map(str::to_string))
}

/// Start the browser again (shown if the owner has it, otherwise as configured), carrying over the
/// cookies and the open address of the tab in use. Used when a headless browser must become visible.
#[doc(hidden)]
pub async fn restart_keeping_session(cfg: &Config) -> Result<String> {
    let (url, cookies, conversation) = {
        let guard = live().lock().await;
        match guard.as_ref() {
            Some(b) => (current_url(b).await, cookies_of(b).await, b.conversation.clone()),
            None => (None, None, None),
        }
    };
    shutdown().await;
    let mut started = start(cfg).await?;
    started.conversation = conversation;
    if let Some(cookies) = cookies.as_ref().map(cookie_params).filter(|c| c.as_array().is_some_and(|a| !a.is_empty())) {
        let _ = started.conn.call("Network.setCookies", json!({"cookies": cookies})).await;
    }
    if let Some(raw) = url.as_deref() {
        if let Ok(parsed) = url::Url::parse(raw) {
            if matches!(parsed.scheme(), "http" | "https") && (local_allowed() || !url_host_obviously_local(&parsed)) {
                let _ = navigate(&mut started, &parsed).await;
            }
        }
    }
    *live().lock().await = Some(started);
    watch_idle();
    Ok(url.unwrap_or_else(|| "about:blank".into()))
}

/// The owner's "forget this site": clear the cookies and stored data Heron's browser holds for it.
/// Starts the browser if it is not running, so what is on disk is cleared too.
pub async fn forget_site(cfg: &Config, site: &str) -> Result<usize> {
    let url = url::Url::parse(site.trim()).map_err(|_| anyhow!("that is not a web address"))?;
    if !matches!(url.scheme(), "http" | "https") {
        bail!("only a web site's data can be forgotten");
    }
    let host = url.host_str().ok_or_else(|| anyhow!("the address has no host"))?.to_ascii_lowercase();
    let origin = url.origin().ascii_serialization();
    let mut guard = live().lock().await;
    if still_open(&mut guard).is_none() {
        *guard = Some(start(cfg).await?);
        watch_idle();
    }
    let b = guard.as_mut().unwrap();
    b.used = Instant::now();
    let mut removed = 0;
    if let Some(cookies) = cookies_of(b).await {
        for c in cookies.as_array().into_iter().flatten() {
            let domain = c["domain"].as_str().unwrap_or("").trim_start_matches('.').to_ascii_lowercase();
            if domain == host || host.ends_with(&format!(".{domain}")) || domain.ends_with(&format!(".{host}")) {
                let _ = b.conn.call("Network.deleteCookies", json!({"name": c["name"], "domain": c["domain"], "path": c["path"]})).await;
                removed += 1;
            }
        }
    }
    for scheme in ["https", "http"] {
        let o = format!("{scheme}://{}", origin.split_once("://").map(|(_, rest)| rest).unwrap_or(&host));
        let _ = b.conn.call("Storage.clearDataForOrigin", json!({"origin": o, "storageTypes": "all"})).await;
    }
    Ok(removed)
}

/// The owner is done. Heron may drive the same window again. This does not unpause by itself.
pub async fn return_from_owner() {
    if let Some(b) = live().lock().await.as_mut() {
        b.used = Instant::now(); // the idle clock starts again from the hand-back
    }
    mark_owner_window(false);
}

/// Close the browser once it has been idle, unless the owner has its window. One watcher at a time.
fn watch_idle() {
    static WATCHING: AtomicBool = AtomicBool::new(false);
    if WATCHING.swap(true, Ordering::SeqCst) {
        return;
    }
    tokio::spawn(async {
        loop {
            tokio::time::sleep(Duration::from_secs(60)).await;
            // The owner may be signing in by hand: their window is not closed under them.
            let idle = match live().lock().await.as_ref() {
                Some(b) => b.used.elapsed() > IDLE && !owner_has_window(),
                None => break,
            };
            if idle {
                shutdown().await;
                break;
            }
        }
        WATCHING.store(false, Ordering::SeqCst);
    });
}

/// The running browser. One that has closed is dropped, so that a new one is started.
fn still_open(guard: &mut Option<Live>) -> Option<&mut Live> {
    if guard.as_mut().is_some_and(|b| !b.alive()) {
        *guard = None;
        last_seen().lock().unwrap().clear();
    }
    guard.as_mut()
}

async fn with_browser<T, F>(ctx: &ToolCtx, work: F) -> Result<T>
where
    F: for<'a> FnOnce(&'a mut Live) -> futures_util::future::BoxFuture<'a, Result<T>>,
{
    refuse_while_owner()?;
    let mut guard = live().lock().await;
    refuse_while_owner()?; // the owner may have taken it while this waited
    if still_open(&mut guard).is_none() {
        *guard = Some(start(&ctx.cfg).await?);
        watch_idle();
    }
    let b = guard.as_mut().unwrap();
    b.used = Instant::now();
    let out = match b.ready_for(&ctx.session_id).await {
        Ok(()) => work(b).await,
        Err(e) => Err(e),
    };
    if out.as_ref().err().map(|e| e.to_string().contains("the browser closed")).unwrap_or(false) {
        *guard = None; // start a fresh one next time
    }
    out
}

// ---------------- pages ----------------

fn local_allowed() -> bool {
    crate::permissions::local_web_fetch_allowed()
}

async fn navigate(b: &mut Live, url: &url::Url) -> Result<()> {
    b.tab.asked = url.to_string();
    let r = b.conn.call("Page.navigate", json!({"url": url.as_str()})).await?;
    if let Some(problem) = r.get("errorText").and_then(|e| e.as_str()).filter(|e| !e.is_empty()) {
        bail!("the page could not be opened ({problem})");
    }
    b.tab.opened = true;
    settle(b).await
}

async fn goto(permit: crate::capability_gate::Permit, b: &mut Live, url: &url::Url) -> Result<()> {
    permit.ensure(crate::capability_gate::ActionKind::Browser)?;
    navigate(b, url).await
}

/// Wait for the page to finish loading, then make sure it did not end up somewhere it must not be.
async fn settle(b: &mut Live) -> Result<()> {
    tokio::time::sleep(Duration::from_millis(250)).await;
    let began = Instant::now();
    while began.elapsed() < Duration::from_secs(15) {
        match b.conn.eval("document.readyState").await {
            Ok(Value::String(state)) if state == "complete" => break,
            _ => tokio::time::sleep(Duration::from_millis(200)).await,
        }
    }
    tokio::time::sleep(Duration::from_millis(200)).await;
    leave_internal_page(b).await
}

/// [`look`] at a page that was opened a while ago, which may have gone elsewhere by itself since.
async fn look_again(b: &mut Live, max_chars: usize) -> Result<String> {
    leave_internal_page(b).await?;
    look(b, max_chars).await
}

/// Close a page that came from this computer or its network.
async fn leave_internal_page(b: &Live) -> Result<()> {
    if local_allowed() {
        return Ok(());
    }
    let here = b.conn.eval("location.href").await.ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default();
    let Ok(url) = url::Url::parse(&here) else { return Ok(()) };
    let from = b.conn.landed.lock().unwrap().get(&b.tab.page).copied();
    if matches!(url.scheme(), "http" | "https") && is_internal(&url, from) {
        let _ = b.conn.call("Page.navigate", json!({"url": "about:blank"})).await;
        bail!("the page led to a local/internal address ({}), so it was closed", url.host_str().unwrap_or(""));
    }
    Ok(())
}

/// Whether the page is an internal one, by its address or by the computer that answered. One that answered
/// on another port than the page's is a proxy the owner set up, which is often on this computer.
fn is_internal(url: &url::Url, from: Option<(IpAddr, u16)>) -> bool {
    url_host_obviously_local(url) || from.is_some_and(|(ip, port)| url.port_or_known_default() == Some(port) && crate::permissions::is_private_ip(&ip))
}

/// Number what can be clicked or filled in, and collect the page's text.
const LOOK: &str = r#"(() => {
  const shown = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  document.querySelectorAll('[data-heron-id]').forEach(e => e.removeAttribute('data-heron-id'));
  const out = []; let n = 0, more = 0;
  for (const el of document.querySelectorAll('a[href], button, input, select, textarea, [role=button], [role=link], [contenteditable=true], summary')) {
    if (!shown(el) || el.disabled || (el.tagName === 'INPUT' && el.type === 'hidden')) continue;
    if (n >= LIMIT) { more++; continue; }
    n++; const id = START + n; el.setAttribute('data-heron-id', id);
    const tag = el.tagName.toLowerCase();
    const kind = tag === 'a' ? 'link' : tag === 'input' ? (['submit', 'button', 'reset', 'image'].includes(el.type) ? 'button' : el.type === 'checkbox' || el.type === 'radio' ? el.type : 'field') : tag === 'textarea' ? 'field' : tag === 'select' ? 'choice' : el.isContentEditable ? 'field' : el.getAttribute('role') === 'link' ? 'button' : 'button';
    const secret = el.type === 'password';
    const text = (el.innerText || (kind === 'button' ? el.value : '') || el.getAttribute('aria-label') || ((el.labels || [])[0] || {}).innerText || el.placeholder || el.name || el.title || el.alt || '').trim().slice(0, 4000);
    const value = secret || el.hasAttribute('data-heron-filled') ? '' : kind === 'field' ? (el.value || '').slice(0, 4000) : kind === 'choice' ? ((el.selectedOptions[0] || {}).text || '') : (kind === 'checkbox' || kind === 'radio') ? (el.checked ? 'on' : 'off') : '';
    const auto = (el.getAttribute('autocomplete') || '').slice(0, 64);
    out.push({ id, kind: secret ? 'password field' : kind, label: text, href: tag === 'a' ? el.href : '', value, auto });
  }
  return JSON.stringify({ title: document.title, url: location.href, text: document.body ? document.body.innerText : '', elements: out, more });
})()"#;

/// A link's address, or nothing when it carries a typed secret: such a link is clicked like a
/// button, and its address never reaches an approval.
fn link_shown(href: &str) -> String {
    if scrub_url(href) == href {
        href.to_string()
    } else {
        String::new()
    }
}

/// [`LOOK`], numbering from `numbers`.
fn look_script(numbers: i64) -> String {
    LOOK.replace("LIMIT", &MAX_ELEMENTS.to_string()).replace("START", &numbers.to_string())
}

async fn look(b: &mut Live, max_chars: usize) -> Result<String> {
    let raw = b.conn.eval(&look_script(b.tab.numbers)).await?;
    let page: Value = serde_json::from_str(raw.as_str().unwrap_or("{}")).unwrap_or_default();
    let mut seen = vec![];
    let mut lines = vec![];
    let mut login_fields = false;
    let here = page_origin(page["url"].as_str().unwrap_or(""));
    for e in page["elements"].as_array().cloned().unwrap_or_default() {
        let el = Element { id: e["id"].as_i64().unwrap_or(0), kind: e["kind"].as_str().unwrap_or("").to_string(), label: scrub_short(e["label"].as_str().unwrap_or(""), 80), href: link_shown(e["href"].as_str().unwrap_or("")), auto: e["auto"].as_str().unwrap_or("").to_string(), page: here.clone() };
        login_fields |= el.kind == "password field";
        login_fields |= matches!(el.auto.to_ascii_lowercase().split_whitespace().next(), Some("username"));
        let mut line = format!("[{}] {} \"{}\"", el.id, el.kind, el.label);
        if el.kind == "link" && !el.href.is_empty() {
            line.push_str(&format!(" -> {}", el.href));
        }
        if let Some(v) = e["value"].as_str().filter(|v| !v.is_empty()) {
            line.push_str(&format!(" (now: {})", scrub_short(v, 60)));
        }
        lines.push(line);
        seen.push(el);
    }
    forget_numbers(b.tab.numbers);
    last_seen().lock().unwrap().extend(seen);
    let more = page["more"].as_i64().unwrap_or(0);
    // A secret the broker typed is redacted before the text is cut, so no part of one survives.
    let text = scrub(page["text"].as_str().unwrap_or("").trim());
    let text: String = text.lines().map(str::trim_end).filter(|l| !l.trim().is_empty()).collect::<Vec<_>>().join("\n");
    let address = page["url"].as_str().unwrap_or("");
    let challenge = signals(b).await.and_then(|s| crate::browser_wait::classify(&s)).filter(|r| *r != crate::browser_wait::WaitReason::SignIn);
    Ok(format!(
        "Page: {}\nAddress: {}\n\n{}\n\nOn this page you can use (by number, with browser_click or browser_type):\n{}{}{}{}",
        scrub(page["title"].as_str().unwrap_or("")),
        scrub_url(address),
        if text.is_empty() { "(the page shows no text)".to_string() } else { crate::util::truncate_middle(&text, max_chars) },
        if lines.is_empty() { "(nothing)".to_string() } else { lines.join("\n") },
        if more > 0 { format!("\n({more} more are not listed)") } else { String::new() },
        if login_fields { saved_logins_note(&b.home, address) } else { String::new() },
        match challenge {
            Some(r) => format!("\n\nThis page asks for {}. Heron does not solve or type these. Call browser_handoff with reason \"{}\" so the owner can finish it in the window; Heron continues when they are done.", r.label(), r.as_str()),
            None => String::new(),
        },
    ))
}

/// What the page shows, for recognising a challenge. Reads no field's value.
async fn signals(b: &Live) -> Option<crate::browser_wait::Signals> {
    let raw = b.conn.eval(crate::browser_wait::DETECT).await.ok()?;
    let mut found: crate::browser_wait::Signals = serde_json::from_str(raw.as_str()?).ok()?;
    found.asked = b.tab.asked.clone();
    Some(found)
}

/// Look at the page in use, while the owner has the window. This reads; it does not click, type or navigate.
async fn peek_signals() -> Option<crate::browser_wait::Signals> {
    let guard = live().lock().await;
    signals(guard.as_ref()?).await
}

/// The saved logins the owner bound to this page's site, by id. No vault names, no secrets.
fn saved_logins_note(home: &Path, address: &str) -> String {
    let Ok(site) = crate::login_broker::Origin::parse(address) else { return String::new() };
    let Ok(registry) = crate::login_broker::Registry::load(home) else { return String::new() };
    let ids: Vec<String> = registry.for_origin(&site).enumerate().map(|(i, e)| format!("\"{}\" ({})", e.id.as_str(), e.name_for_model(i + 1))).collect();
    if ids.is_empty() {
        return format!("\n\nNo saved login is set up for {site}. The owner can sign in themselves (browser_handoff) or add one on the Passwords page.");
    }
    format!("\n\nSaved logins for {site} (use browser_sign_in with login and site \"{site}\"): {}", ids.join(", "))
}

fn max_chars(args: &Value) -> usize {
    opt_i64(args, "max_chars").unwrap_or(6000).clamp(500, 40_000) as usize
}

async fn open(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let url = check_url(arg_str(args, "url")?).await?;
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_open", args), ctx)?;
    let limit = max_chars(args);
    with_browser(ctx, |b| {
        Box::pin(async move {
            goto(permit, b, &url).await?;
            look(b, limit).await
        })
    })
    .await
}

async fn read(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let limit = max_chars(args);
    with_browser(ctx, |b| {
        Box::pin(async move {
            if !b.tab.opened {
                bail!("no page is open yet. Open one with browser_open first");
            }
            look_again(b, limit).await
        })
    })
    .await
}

fn find_script(id: i64, then: &str) -> String {
    format!("(() => {{ const el = document.querySelector('[data-heron-id=\"{id}\"]'); if (!el) return 'gone'; {then} }})()")
}

/// Get `el` ready for text, or pick the choice named `wanted` (a JSON string).
fn fill_script(wanted: &str) -> String {
    format!("el.scrollIntoView({{block: 'center'}}); if (el.tagName === 'SELECT') {{ const want = {wanted}.trim().toLowerCase(); const o = [...el.options].find(o => o.text.trim().toLowerCase() === want || o.value.toLowerCase() === want); if (!o) return 'no such choice: ' + [...el.options].map(o => o.text.trim()).join(', '); el.value = o.value; el.dispatchEvent(new Event('input', {{bubbles: true}})); el.dispatchEvent(new Event('change', {{bubbles: true}})); return 'chosen'; }} el.focus(); if (el.select) el.select(); return 'ready';")
}

const GONE: &str = "that item is no longer on the page (the page has changed). Look at the page again with browser_read and use the new numbers";

async fn click(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let id = args.get("id").and_then(|i| i.as_i64()).ok_or_else(|| anyhow!("'id' (the number shown next to the item) is required"))?;
    let limit = max_chars(args);
    // A plain link is followed by opening its address, so nothing the page attached to the click runs.
    let link = match link_target(args) {
        Some(href) => Some(check_url(&href).await?),
        None => None,
    };
    let page = element(args).map(|e| e.page).unwrap_or_default();
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_click", args), ctx)?;
    with_browser(ctx, |b| {
        Box::pin(async move {
            if !b.tab.opened {
                bail!("no page is open yet. Open one with browser_open first");
            }
            if let Some(url) = link {
                goto(permit, b, &url).await?;
                return look(b, limit).await;
            }
            permit.ensure(crate::capability_gate::ActionKind::Browser)?;
            // A page on another site can number an item of its own the same.
            let same_site = if page.is_empty() { String::new() } else { format!("if (location.origin !== {}) return 'gone'; ", serde_json::to_string(&page)?) };
            let at = b.conn.eval(&find_script(id, &format!("{same_site}el.scrollIntoView({{block: 'center', inline: 'center'}}); const r = el.getBoundingClientRect(); return JSON.stringify({{x: r.left + r.width / 2, y: r.top + r.height / 2}});"))).await?;
            let at = at.as_str().unwrap_or("gone");
            if at == "gone" {
                bail!("{GONE}");
            }
            let at: Value = serde_json::from_str(at)?;
            b.conn.click_at(at["x"].as_f64().unwrap_or(0.0), at["y"].as_f64().unwrap_or(0.0)).await?;
            settle(b).await?;
            look(b, limit).await
        })
    })
    .await
}

async fn type_into(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let id = args.get("id").and_then(|i| i.as_i64()).ok_or_else(|| anyhow!("'id' (the number shown next to the item) is required"))?;
    if let Some(el) = element(args) {
        if let Some(msg) = crate::login_fill::typing_block(&el.kind, &el.auto) {
            bail!("{msg}");
        }
    }
    let text = arg_str(args, "text")?.to_string();
    let submit = crate::tools::opt_bool(args, "submit");
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_type", args), ctx)?;
    type_text(permit, id, &text, submit, ctx, max_chars(args)).await
}

/// Type `text` into field `id`.
async fn type_text(permit: crate::capability_gate::Permit, id: i64, text: &str, submit: bool, ctx: &ToolCtx, limit: usize) -> Result<String> {
    let text = text.to_string();
    with_browser(ctx, |b| {
        Box::pin(async move {
            permit.ensure(crate::capability_gate::ActionKind::Browser)?;
            if !b.tab.opened {
                bail!("no page is open yet. Open one with browser_open first");
            }
            let wanted = serde_json::to_string(&text)?;
            // A list of choices is set by picking the option with that text; anything else is typed into.
            let prepared = b.conn.eval(&find_script(id, &fill_script(&wanted))).await?;
            match prepared.as_str().unwrap_or("gone") {
                "gone" => bail!("{GONE}"),
                "chosen" => {}
                "ready" => {
                    b.conn.call("Input.insertText", json!({"text": text})).await?;
                }
                other => bail!("{}", scrub(other)),
            }
            if submit {
                b.conn.press_enter().await?;
            }
            settle(b).await?;
            look(b, limit).await
        })
    })
    .await
}

fn describe(args: &Value) -> String {
    match element(args) {
        Some(e) => format!("{} \"{}\"", e.kind, e.label),
        None => format!("item {}", args.get("id").map(|i| i.to_string()).unwrap_or_default()),
    }
}

pub fn tools() -> Vec<FnTool> {
    let limit = json!({"type": "integer", "description": "How much of the page's text to return. Default 6000"});
    vec![
        FnTool {
            name: "browser_open",
            description: "Open a web address in a real browser and return what the page shows: its text, and a numbered list of the links, buttons and fields on it. Use this instead of web_fetch when a page needs JavaScript, or when you need to click or fill something in. The browser has its own profile with no logins unless the user signed in there.",
            parameters: schema(json!({"url": {"type": "string"}, "max_chars": limit.clone()}), &["url"]),
            summary: |a| a.get("url").and_then(|u| u.as_str()).unwrap_or("").to_string(),
            risk: |a, c| if a.get("url").and_then(|u| u.as_str()).map(|u| c.seen_urls.contains(u)).unwrap_or(false) { Effect::NetworkRead } else { Effect::NetworkEgress },
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(open(a, c)),
        },
        FnTool {
            name: "browser_read",
            description: "Look again at the page that is open in the browser (for example after it has changed) and get fresh numbers for what is on it.",
            parameters: schema(json!({"max_chars": limit.clone()}), &[]),
            summary: |_| String::new(),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(read(a, c)),
        },
        FnTool {
            name: "browser_click",
            description: "Click an item on the open page by its number from the latest browser_open or browser_read. Returns the page as it is afterwards.",
            parameters: schema(json!({"id": {"type": "integer"}, "max_chars": limit.clone()}), &["id"]),
            summary: |a| format!("click {}", describe(a)),
            // Before any outside content, a link the conversation already had is reading. Anything
            // else may send, buy or change something. Once outside content is present, the click
            // itself asks, link or not.
            risk: |a, c| {
                // A purchase control always asks, in every mode. The owner pays. Heron does not.
                if element(a).is_some_and(|e| crate::login_fill::is_purchase(&e.label)) {
                    return Effect::SensitiveWrite;
                }
                if c.tainted.load(Ordering::SeqCst) {
                    return Effect::ExternalWrite;
                }
                match link_target(a) {
                    Some(href) if c.seen_urls.contains(&href) => Effect::NetworkRead,
                    Some(_) => Effect::NetworkEgress,
                    None => Effect::ExternalWrite,
                }
            },
            detail: Some(|a, _| match link_target(a) {
                Some(href) => format!("Follow the link {} to {href}", describe(a)),
                None => match element(a).map(|e| e.page).filter(|page| !page.is_empty()) {
                    Some(page) => format!("Click the {} on {page}, the page open in the browser", describe(a)),
                    None => format!("Click the {} on the page open in the browser", describe(a)),
                },
            }),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(click(a, c)),
        },
        FnTool {
            name: "browser_type",
            description: "Type text into a field on the open page (or pick an option in a list of choices) by its number. Set submit to true to press Enter afterwards. Returns the page as it is afterwards.",
            parameters: schema(json!({"id": {"type": "integer"}, "text": {"type": "string"}, "submit": {"type": "boolean"}, "max_chars": limit}), &["id", "text"]),
            summary: |a| {
                if element(a).is_some_and(|e| crate::login_fill::typing_block(&e.kind, &e.auto).is_some()) {
                    return format!("type into {}", describe(a));
                }
                format!("type \"{}\" into {}{}", crate::util::preview(a.get("text").and_then(|t| t.as_str()).unwrap_or(""), 80), describe(a), if a.get("submit").and_then(|s| s.as_bool()).unwrap_or(false) { " and press Enter" } else { "" })
            },
            risk: |a, _| if element(a).is_some_and(|e| crate::login_fill::typing_block(&e.kind, &e.auto).is_some()) { Effect::SensitiveWrite } else { Effect::ExternalWrite },
            detail: Some(|a, _| {
                if element(a).is_some_and(|e| crate::login_fill::typing_block(&e.kind, &e.auto).is_some()) {
                    return "Type into a password or card field. The text from the conversation is not shown, and a password is filled from the Keychain or 1Password instead.".into();
                }
                format!("Type this into the {} on the page open in the browser{}:\n\n{}", describe(a), if a.get("submit").and_then(|s| s.as_bool()).unwrap_or(false) { ", then press Enter" } else { "" }, a.get("text").and_then(|t| t.as_str()).unwrap_or(""))
            }),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(type_into(a, c)),
        },
        FnTool {
            name: sign_in::TOOL,
            description: "Sign in to the site that is open with a login the owner saved for it. Heron finds the sign-in form, fills in the username and password from its password vault, the Keychain or 1Password, and presses the button, also when the site asks for the username and the password on two pages. Pass the saved login id and the site (both are listed under a page with a sign-in form). Do not pass the secret. Heron asks the owner once. Use this rather than browser_fill_login.",
            parameters: schema(json!({"login": {"type": "string", "description": "The saved login id, such as github-com. Not the secret."}, "site": {"type": "string", "description": "The https site that is open, such as https://github.com."}}), &["login", "site"]),
            summary: |a| format!("sign in to {} with saved login {}", site_arg(a), login_arg(a)),
            risk: |_, _| Effect::SensitiveWrite,
            detail: Some(|a, c| sign_in::detail(a, &c.cfg.home)),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(sign_in::run(a, c)),
        },
        FnTool {
            name: "browser_fill_login",
            description: "Fill one username or password field with a login the owner saved for this site. Only for a sign-in form with an unusual layout, such as one that also asks for a company code. Not for a form browser_sign_in refused because of where or how it sends, and not for signing up or changing a password. Pass the field number from browser_read, the saved login id and the site (both are listed under the page when a login is set up for it). Heron checks that the page is still on that https site, then reads the secret from the Keychain or 1Password on this computer and types it. Do not pass the secret. Card fields are refused. Heron asks at this computer before typing.",
            parameters: schema(
                json!({"id": {"type": "integer"}, "login": {"type": "string", "description": "The saved login id, such as work-github. Not a vault item and not the secret."}, "site": {"type": "string", "description": "The https site the login is for, such as https://github.com."}, "field": {"type": "string", "enum": ["username", "password"]}}),
                &["id", "login", "site"],
            ),
            summary: |a| format!("fill the {} for saved login {} on {}", login_field_arg(a), login_arg(a), site_arg(a)),
            risk: |_, _| Effect::SensitiveWrite,
            detail: Some(|a, c| fill_detail(a, &c.cfg.home)),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(fill_login(a, c)),
        },
        FnTool {
            name: "browser_handoff",
            description: "Give the owner the browser window and wait for them, in this run only, when a page needs a person: a CAPTCHA, a two-factor code, a passkey, or a sign-in. Heron never solves these. It does not click, type, or navigate until the owner hands the window back or the page moves on past the challenge, then it continues and returns the page. Also use this when the owner should pay or look for themselves.",
            parameters: schema(json!({"reason": {"type": "string", "enum": ["captcha", "two_factor", "passkey", "sign_in"], "description": "What the owner needs to do. Left out, Heron reads it from the page."}}), &[]),
            summary: |a| match a.get("reason").and_then(|v| v.as_str()).and_then(crate::browser_wait::WaitReason::parse) {
                Some(r) => format!("hand the browser window to the owner for {}", r.label()),
                None => "hand the browser window to the owner".into(),
            },
            risk: |_, _| Effect::Privileged,
            detail: Some(|_, _| "Stop driving the browser, show its window, and wait in this run until the owner hands it back or the page moves on. Other work carries on. The secret and the page are not copied into this request.".into()),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(handoff_tool(a, c)),
        },
        page_check::tool(),
    ]
}

fn login_field_arg(a: &Value) -> &'static str {
    crate::login_fill::login_field(a.get("field").and_then(|v| v.as_str())).map(crate::login_fill::field_name).unwrap_or("password")
}

fn login_arg(a: &Value) -> String {
    a.get("login").and_then(|v| v.as_str()).and_then(|v| crate::login_broker::LoginRef::parse(v).ok()).map(|l| l.as_str().to_string()).unwrap_or_else(|| "(not a saved login id)".into())
}

fn site_arg(a: &Value) -> String {
    a.get("site").and_then(|v| v.as_str()).and_then(|v| crate::login_broker::Origin::parse(v).ok()).map(|o| o.host().to_string()).unwrap_or_else(|| "(not an https site)".into())
}

/// The approval: the site, the owner's label for the login and where it is kept. Never the secret.
fn fill_detail(a: &Value, home: &Path) -> String {
    let field = login_field_arg(a);
    let site = site_arg(a);
    let entry = a.get("login").and_then(|v| v.as_str()).and_then(|v| crate::login_broker::LoginRef::parse(v).ok()).and_then(|id| crate::login_broker::Registry::load(home).ok()?.get(&id).cloned());
    match entry {
        Some(e) if a.get("site").and_then(|v| v.as_str()).and_then(|v| crate::login_broker::Origin::parse(v).ok()).is_some_and(|o| e.opens_on(&o)) => format!(
            "Sign in to {site} with \u{201c}{}\u{201d}. Heron types the {field} from {} into the field on {site}, only if the page is still on {}. The secret is not shown.",
            e.label,
            e.vault.source(),
            a["site"].as_str().and_then(|v| crate::login_broker::Origin::parse(v).ok()).unwrap_or(e.site.origin)
        ),
        Some(e) => format!("Refuse: the saved login \u{201c}{}\u{201d} is for {}, not {site}. Nothing will be read or typed.", e.label, e.site.origin.host()),
        None => format!("Refuse: there is no saved login {} for {site}. Nothing will be read or typed.", login_arg(a)),
    }
}

/// How long a run waits for the owner before it stops waiting (the window stays with them).
pub(crate) const OWNER_WAIT: Duration = Duration::from_secs(15 * 60);

/// Hand the window to the owner and wait, in this run only, until they hand it back or the page
/// moves on past the challenge. No global pause; other runs carry on. Resuming approves nothing and
/// clears no taint, and what the page shows afterwards is outside content like any page.
async fn handoff_tool(args: &Value, ctx: &ToolCtx) -> Result<String> {
    use crate::browser_wait::{self as wait, Resume, WaitReason, WaitingForOwner};
    let asked = match args.get("reason").and_then(|v| v.as_str()) {
        Some(raw) => Some(WaitReason::parse(raw).ok_or_else(|| anyhow!("reason must be captcha, two_factor, passkey or sign_in"))?),
        None => None,
    };
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_handoff", args), ctx)?;
    permit.ensure(crate::capability_gate::ActionKind::Browser)?;
    let start = match still_open(&mut *live().lock().await) {
        Some(b) => {
            b.ready_for(&ctx.session_id).await?;
            signals(b).await.unwrap_or_default()
        }
        None => Default::default(),
    };
    let reason = asked.or_else(|| wait::classify(&start)).unwrap_or(WaitReason::SignIn);
    let address = hand_over(&ctx.cfg, Some(&ctx.session_id)).await?;
    let site = url::Url::parse(&address).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    ctx.store.audit(&ctx.session_id, "browser_handoff", &site, "allowed", &format!("waiting for the owner: {}", reason.as_str()));
    wait::begin(WaitingForOwner { session_id: ctx.session_id.clone(), reason, site: site.clone(), since: crate::util::now_ts() });
    struct EndWait<'a> {
        session: &'a str,
        finished: bool,
    }
    impl Drop for EndWait<'_> {
        fn drop(&mut self) {
            crate::browser_wait::end(self.session);
            if !self.finished {
                // The run was stopped, and with it everything that would use this page.
                mark_owner_window(false);
            }
        }
    }
    let mut end = EndWait { session: &ctx.session_id, finished: false };
    let start = if start.url.is_empty() { wait::Signals { url: address.clone(), ..Default::default() } } else { start };
    let resumed = wait::wait(&start, owner_has_window, peek_signals, Duration::from_secs(1), OWNER_WAIT).await;
    end.finished = true;
    let shown = crate::util::preview(&scrub_url(&address), 120);
    match resumed {
        Resume::TimedOut => {
            *OWNER_UNTIL.lock().unwrap() = Some(Instant::now() + OWNER_GRACE);
            Ok(format!("The owner has not finished {} on {site} yet. Heron stopped waiting. The window stays with the owner until they hand it back, or for ten more minutes; Heron does not drive it before then.\nAddress: {shown}", reason.label()))
        }
        Resume::HandedBack | Resume::MovedOn => {
            if resumed == Resume::MovedOn {
                return_from_owner().await;
            }
            let how = if resumed == Resume::MovedOn { "The page moved on" } else { "The owner handed the browser back" };
            let limit = max_chars(args);
            let page = with_browser(ctx, |b| Box::pin(async move { look_again(b, limit).await })).await.unwrap_or_default();
            Ok(format!("{how} after {}. Heron may drive the browser again. This approved nothing: actions still ask as before.\n\n{page}", reason.label()))
        }
    }
}

const FILL_FIELD: &str = include_str!("browser/fill_field.js");

/// Call `function` in a fresh isolated world of the page: it sees the page's elements, and the page's
/// scripts cannot see or replace anything in it. If the page moves on, the call fails.
async fn in_own_world(b: &Live, function: &str, arguments: Value) -> Result<Value> {
    let tree = b.conn.call("Page.getFrameTree", json!({})).await?;
    let frame = tree["frameTree"]["frame"]["id"].as_str().ok_or_else(|| anyhow!("the page is not ready"))?;
    let world = b.conn.call("Page.createIsolatedWorld", json!({"frameId": frame, "worldName": "heron"})).await?;
    let context = world["executionContextId"].as_i64().ok_or_else(|| anyhow!("the page is not ready"))?;
    let arguments: Vec<Value> = arguments.as_array().into_iter().flatten().map(|v| json!({"value": v})).collect();
    let answer = b.conn.call("Runtime.callFunctionOn", json!({"functionDeclaration": function, "executionContextId": context, "arguments": arguments, "returnByValue": true, "awaitPromise": true})).await?;
    if answer.get("exceptionDetails").is_some() {
        bail!("the page could not be filled in"); // its own words are not repeated: they may hold what was typed
    }
    Ok(answer["result"]["value"].clone())
}

/// The vault the broker reads. Tests count reads on a fake one.
fn vault(cfg: &Arc<Config>) -> Box<dyn crate::login_broker::Vault> {
    #[cfg(test)]
    {
        let _ = cfg;
        Box::new(&tests::FAKE_VAULT)
    }
    #[cfg(not(test))]
    {
        Box::new(crate::login_broker::HostVault(cfg.clone()))
    }
}

/// Fill a saved login. The order is fixed: take the permit, check the live page and field against
/// the owner's binding, read the vault, type. A refused step reads nothing and types nothing.
async fn fill_login(args: &Value, ctx: &ToolCtx) -> Result<String> {
    use crate::capability_gate::{take, target_of, ActionKind};
    use crate::login_broker::{self as broker, LoginRef, Origin};
    crate::login_fill::reject_secret_args(args).map_err(|e| anyhow!(e))?;
    let id = args.get("id").and_then(|i| i.as_i64()).ok_or_else(|| anyhow!("'id' (the number shown next to the field) is required"))?;
    let login = LoginRef::parse(arg_str(args, "login")?).map_err(|e| anyhow!(e))?;
    let site = Origin::parse(arg_str(args, "site")?).map_err(|e| anyhow!(e))?;
    let field = crate::login_fill::login_field(args.get("field").and_then(|v| v.as_str())).map_err(|e| anyhow!(e))?;
    // 1. The permit, bound to this site and this login. Nothing has been looked up yet.
    let permit = take(ActionKind::Login, &target_of("browser_fill_login", args), ctx)?;
    permit.ensure(ActionKind::Login)?;
    let entry = broker::Registry::load(&ctx.cfg.home)?.get(&login).cloned();
    // The page is asked before and after the vault, which can wait for the owner to unlock it: the browser is
    // free meanwhile, so another conversation can use it.
    let entry = Arc::new(entry);
    let label = entry.as_ref().as_ref().map(|e| e.name_for_model(1)).unwrap_or_else(|| login.as_str().to_string());
    let limit = max_chars(args);
    // 2. The live page, its frame, its form and the field, against the binding.
    let (admitted, live) = with_browser(ctx, |b| {
        let (entry, site) = (entry.clone(), site.clone());
        Box::pin(async move { admitted_field(b, id, entry.as_ref().as_ref(), &site, field).await })
    })
    .await?;
    // 3. The vault, in this process, only now.
    let secret = tokio::task::spawn_blocking({
        let (entry, site, cfg) = (entry.clone(), site.clone(), ctx.cfg.clone());
        move || broker::unlock(entry.as_ref().as_ref(), &site, &live, field, &*vault(&cfg))
    })
    .await
    .map_err(|_| anyhow!("the login lookup stopped. Nothing was typed."))?
    .map_err(|e| anyhow!(e))?;
    if field == crate::login_fill::LoginField::Password && secret.expose().chars().count() < sign_in::SHORTEST {
        bail!("{}", sign_in::TOO_SHORT);
    }
    with_browser(ctx, move |b| {
        Box::pin(async move {
            permit.ensure(ActionKind::Login)?;
            // A username is no secret, and hiding it would blank every later page that greets its owner.
            if field == crate::login_fill::LoginField::Password {
                typed_secrets().lock().unwrap_or_else(|e| e.into_inner()).remember(&secret);
            }
            // 4. Type, in one step with a check that the page is still what was admitted in step 2.
            let typed = type_secret(b, id, &admitted, &secret, limit).await;
            typed.map_err(|e| anyhow!("{}", scrub(&broker::redact(&format!("{e:#}"), &secret))))
                .map(|page| crate::login_fill::filled_note(&label, site.as_str(), field, &scrub(&page), secret.expose()))
        })
    })
    .await
}

/// What the page says about field `id`, when the login may be typed there: as it said it, and read.
async fn admitted_field(b: &mut Live, id: i64, entry: Option<&crate::login_broker::LoginEntry>, site: &crate::login_broker::Origin, field: crate::login_fill::LoginField) -> Result<(String, crate::login_broker::LiveField)> {
    if !b.tab.opened {
        bail!("no page is open yet. Open one with browser_open first");
    }
    let raw = in_own_world(b, FILL_FIELD, json!([id, null, ""])).await?;
    let raw = raw.as_str().unwrap_or("gone").to_string();
    if raw == "gone" {
        bail!("{GONE}");
    }
    let live = serde_json::from_str(&raw).map_err(|_| anyhow!("the page did not describe the field"))?;
    crate::login_broker::admit(entry, site, &live, field).map_err(|e| anyhow!("{e}"))?;
    Ok((raw, live))
}

async fn type_secret(b: &mut Live, id: i64, admitted: &str, secret: &crate::login_broker::Secret, limit: usize) -> Result<String> {
    refuse_while_owner()?;
    if !b.tab.opened {
        bail!("{GONE}");
    }
    let done = in_own_world(b, FILL_FIELD, json!([id, admitted, secret.expose()])).await?;
    match done.as_str().unwrap_or("gone") {
        "typed" => {}
        "moved" => bail!("{}", crate::login_broker::Refusal::PageMoved),
        "unfocused" => bail!("The field could not be selected, so nothing was typed."),
        "ignored" => bail!("The page did not take what Heron filled in. The owner can sign in themselves (browser_handoff)."),
        _ => bail!("{GONE}"),
    }
    settle(b).await?;
    look(b, limit).await
}

#[cfg(test)]
mod tests {
    /// The page list is process-wide. These tests must not replace it under each other.
    pub(super) fn hold_page() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: std::sync::OnceLock<std::sync::Mutex<()>> = std::sync::OnceLock::new();
        LOCK.get_or_init(|| std::sync::Mutex::new(())).lock().unwrap_or_else(|e| e.into_inner())
    }

    #[test]
    fn a_page_is_internal_by_its_address_or_by_who_answered() {
        use super::{is_internal, landing};
        use serde_json::json;
        let url = |u: &str| url::Url::parse(u).unwrap();
        let at = |ip: &str, port: u16| Some((ip.parse().unwrap(), port));
        assert!(is_internal(&url("http://192.168.1.4/"), None) && is_internal(&url("http://router.example/"), at("192.168.1.4", 80)));
        assert!(is_internal(&url("https://x.example/"), at("::1", 443)) && is_internal(&url("http://x.example:8080/"), at("127.0.0.1", 8080)));
        assert!(!is_internal(&url("https://x.example/"), at("93.184.216.34", 443)) && !is_internal(&url("https://x.example/"), None));
        assert!(!is_internal(&url("https://x.example/"), at("127.0.0.1", 7890)), "a proxy on this computer");

        let mut event = json!({"method": "Network.responseReceived", "sessionId": "tab", "params": {"type": "Document", "requestId": "1", "loaderId": "1", "response": {"remoteIPAddress": "[::1]", "remotePort": 80}}});
        assert_eq!(landing(&event), Some(("tab".into(), at("::1", 80))));
        event["params"]["response"] = json!({});
        assert_eq!(landing(&event), Some(("tab".into(), None)));
        event["params"]["requestId"] = "2".into();
        assert_eq!(landing(&event), None, "a request of the page");
    }

    /// With a real browser, when HERON_TEST_BROWSER names one: who answered is known, a page that answers from
    /// this computer is closed whatever its name, and a closed tab or browser is replaced.
    #[tokio::test]
    async fn a_real_browser_reports_who_answered_and_recovers() {
        use super::*;
        let Some(program) = std::env::var("HERON_TEST_BROWSER").ok().filter(|b| b != "1") else { return };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let port = listener.local_addr().unwrap().port();
        tokio::spawn(async move { axum::serve(listener, axum::Router::new().route("/", axum::routing::get(|| async { axum::response::Html("<p>Router settings</p>") }))).await });
        let dir = tempfile::tempdir().unwrap();
        let (conn, child) = launch(Path::new(&program), dir.path(), true, &["--host-resolver-rules=MAP public.example 127.0.0.1".into()]).await.unwrap();
        let mut b = attach(conn, Some(child), dir.path().into()).await.unwrap();
        b.ready_for("a").await.unwrap();
        let refused = navigate(&mut b, &url::Url::parse(&format!("http://public.example:{port}/")).unwrap()).await.unwrap_err().to_string();
        assert!(refused.contains("local/internal address (public.example)"), "{refused}");
        assert_eq!(b.conn.landed.lock().unwrap().get(&b.tab.page), Some(&("127.0.0.1".parse().unwrap(), port)));

        let closed = b.tab.target_id.clone();
        b.conn.call("Target.closeTarget", json!({"targetId": &closed})).await.unwrap();
        while b.has_tab(&closed).await.unwrap() {
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        b.ready_for("a").await.unwrap();
        assert!(b.tab.target_id != closed && !b.tab.opened && b.conn.eval("1 + 1").await.unwrap() == 2, "a new tab");

        b.child.as_mut().unwrap().start_kill().unwrap();
        let began = Instant::now();
        while b.alive() {
            assert!(began.elapsed() < Duration::from_secs(10));
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        let mut guard = Some(b);
        assert!(still_open(&mut guard).is_none() && guard.is_none());
    }

    #[test]
    fn local_pages_need_an_explicit_yes() {
        // "0" means no: the same as leaving it unset, so other tests are unaffected.
        std::env::set_var("HERON_ALLOW_LOCAL_FETCH", "0");
        assert!(!super::local_allowed());
        std::env::remove_var("HERON_ALLOW_LOCAL_FETCH");
        assert!(!super::local_allowed());
    }

    #[test]
    #[cfg(unix)]
    fn is_root_matches_the_effective_user() {
        let id = std::process::Command::new("/usr/bin/id").arg("-u").output().unwrap();
        assert_eq!(super::is_root(), String::from_utf8_lossy(&id.stdout).trim() == "0");
    }

    #[test]
    fn a_click_after_outside_content_asks_even_for_a_known_link() {
        use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
        let _page = hold_page();
        *super::last_seen().lock().unwrap() = vec![super::Element { id: 3, kind: "link".into(), label: "Docs".into(), href: "https://example.com/docs".into(), auto: String::new(), page: String::new() }];
        let click = super::tools().into_iter().find(|t| t.name == "browser_click").unwrap();
        let typed = super::tools().into_iter().find(|t| t.name == "browser_type").unwrap();
        let args = serde_json::json!({"id": 3, "text": "hello"});
        let tainted = crate::permissions::test_ctx(true);
        tainted.seen_urls.note("https://example.com/docs");
        assert_eq!((click.risk)(&args, &tainted), Effect::ExternalWrite);
        assert_eq!((typed.risk)(&args, &tainted), Effect::ExternalWrite);
        for mode in [Mode::Ask, Mode::Auto, Mode::Yolo] {
            let policy = Policy::new(mode, &["browser_click:*".into(), "browser_type:*".into(), "*".into()], &[]);
            for (tool, effect) in [("browser_click", (click.risk)(&args, &tainted)), ("browser_type", (typed.risk)(&args, &tainted))] {
                let verdict = policy.decide(&Call { tool, summary: "click", effect, read_target: None }, &tainted);
                assert_eq!(verdict, Verdict::Ask, "{mode:?} {tool}");
            }
        }
        let clean = crate::permissions::test_ctx(false);
        clean.seen_urls.note("https://example.com/docs");
        assert_eq!((click.risk)(&args, &clean), Effect::NetworkRead, "a known link is still reading before any outside content");
    }

    pub(super) static FAKE_VAULT: crate::login_broker::fake::FakeVault = crate::login_broker::fake::FakeVault::new("ada@example.com", CANARY);
    const CANARY: &str = "canary-Zq7!vault-secret-91";

    /// A context whose home holds one saved login for https://github.com, with no browser.
    fn login_ctx(dir: &std::path::Path) -> crate::tools::ToolCtx {
        use crate::login_broker::*;
        let mut reg = Registry::default();
        reg.put(LoginEntry { id: LoginRef::parse("work-github").unwrap(), label: "Work GitHub".into(), site: SiteBinding { origin: Origin::parse("https://github.com").unwrap() }, vault: VaultItem::Keychain { service: "github.com".into(), account: None } }).unwrap();
        reg.save(dir).unwrap();
        let mut ctx = crate::permissions::test_ctx(false);
        let mut cfg = crate::config::Config { home: dir.to_path_buf(), ..Default::default() };
        cfg.agent.browser = "off".into();
        ctx.cfg = std::sync::Arc::new(cfg);
        ctx
    }

    #[test]
    fn a_saved_login_is_asked_about_and_the_approval_shows_the_site_not_the_secret() {
        use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
        let _page = hold_page();
        let dir = tempfile::tempdir().unwrap();
        let ctx = login_ctx(dir.path());
        *super::last_seen().lock().unwrap() = vec![super::Element { id: 4, kind: "password field".into(), label: "Password".into(), href: String::new(), auto: "current-password".into(), page: String::new() }];
        let typed = super::tools().into_iter().find(|t| t.name == "browser_type").unwrap();
        let fill = super::tools().into_iter().find(|t| t.name == "browser_fill_login").unwrap();
        let typed_args = serde_json::json!({"id": 4, "text": CANARY});
        let fill_args = serde_json::json!({"id": 4, "login": "work-github", "site": "https://github.com", "password": CANARY});
        assert_eq!((typed.risk)(&typed_args, &ctx), Effect::SensitiveWrite);
        assert_eq!((fill.risk)(&fill_args, &ctx), Effect::SensitiveWrite);
        let typed_summary = (typed.summary)(&typed_args);
        let fill_summary = (fill.summary)(&fill_args);
        let typed_detail = (typed.detail.unwrap())(&typed_args, &ctx);
        let fill_detail = (fill.detail.unwrap())(&fill_args, &ctx);
        for text in [typed_summary.as_str(), fill_summary.as_str(), typed_detail.as_str(), fill_detail.as_str()] {
            assert!(!text.contains(CANARY), "{text}");
        }
        assert!(fill_summary.contains("github.com") && fill_summary.contains("work-github"), "{fill_summary}");
        assert!(fill_detail.contains("github.com") && fill_detail.contains("Work GitHub") && fill_detail.contains("Keychain"), "{fill_detail}");
        assert!(!fill_detail.contains("Refuse"), "{fill_detail}");
        // The approval for another site says it will be refused, and never names the vault item.
        let elsewhere = (fill.detail.unwrap())(&serde_json::json!({"id": 4, "login": "work-github", "site": "https://evil.example"}), &ctx);
        assert!(elsewhere.starts_with("Refuse") && elsewhere.contains("evil.example"), "{elsewhere}");
        let unknown = (fill.detail.unwrap())(&serde_json::json!({"id": 4, "login": "github.com", "site": "https://github.com"}), &ctx);
        assert!(unknown.starts_with("Refuse"), "{unknown}");
        for mode in [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo] {
            let policy = Policy::new(mode, &["*".into(), "browser_fill_login:*".into()], &[]);
            let verdict = policy.decide(&Call { tool: "browser_fill_login", summary: &fill_summary, effect: Effect::SensitiveWrite, read_target: None }, &ctx);
            let expect = if mode == Mode::ReadOnly { Verdict::Deny("read-only mode: this action would change something. Switch mode to allow it.".into()) } else { Verdict::Ask };
            assert_eq!(verdict, expect, "{mode:?}");
        }
    }

    #[tokio::test]
    async fn an_unapproved_or_misbound_fill_reads_nothing_from_the_vault() {
        use crate::capability_gate::{harness_token, scope};
        use crate::permissions::Effect;
        let dir = tempfile::tempdir().unwrap();
        let ctx = login_ctx(dir.path());
        let before = FAKE_VAULT.reads();
        let args_a = serde_json::json!({"id": 4, "login": "work-github", "site": "https://github.com"});
        let args_b = serde_json::json!({"id": 4, "login": "work-github", "site": "https://evil.example"});

        // No approval at all.
        let err = super::fill_login(&args_a, &ctx).await.unwrap_err().to_string();
        assert!(err.contains("no approved capability"), "{err}");
        // An approval for site A, spent on site B.
        let token = harness_token(&ctx, "browser_fill_login", &args_a, Effect::SensitiveWrite).unwrap();
        let err = scope(token, super::fill_login(&args_b, &ctx)).await.unwrap_err().to_string();
        assert!(err.contains("different target"), "{err}");
        // An approval of the right call, with no browser to check the page: still nothing read.
        let token = harness_token(&ctx, "browser_fill_login", &args_a, Effect::SensitiveWrite).unwrap();
        let err = scope(token, super::fill_login(&args_a, &ctx)).await.unwrap_err().to_string();
        assert!(!err.contains(CANARY), "{err}");
        // An approval for a different kind of action does not unlock a login.
        let token = harness_token(&ctx, "browser_type", &args_a, Effect::ExternalWrite).unwrap();
        let err = scope(token, super::fill_login(&args_a, &ctx)).await.unwrap_err().to_string();
        assert!(err.contains("different kind") || err.contains("different target"), "{err}");
        // A secret in the arguments is refused before anything else, without being repeated.
        let err = super::fill_login(&serde_json::json!({"id": 4, "login": "work-github", "site": "https://github.com", "password": CANARY}), &ctx).await.unwrap_err().to_string();
        assert!(!err.contains(CANARY), "{err}");
        assert_eq!(FAKE_VAULT.reads(), before, "a refused fill read the vault");
    }

    #[test]
    fn a_typed_secret_is_redacted_from_later_pages() {
        let secret = crate::login_broker::Secret::new(CANARY.into());
        super::typed_secrets().lock().unwrap().remember(&secret);
        let page = format!("Show password: {CANARY}");
        assert_eq!(super::scrub(&page), "Show password: [redacted]");
        let note = crate::login_fill::filled_note("Work GitHub", "https://github.com", crate::login_fill::LoginField::Password, &super::scrub(&page), secret.expose());
        assert!(!note.contains(CANARY), "{note}");
    }

    /// A real page that echoes a typed secret every way `look` reports: a GET form's address, a link,
    /// a label and a field cut mid-secret. Runs only when HERON_TEST_BROWSER names a browser.
    #[tokio::test(flavor = "multi_thread")]
    #[allow(clippy::await_holding_lock)] // the page list is process-wide; the test holds it throughout
    async fn a_page_that_echoes_a_typed_secret_shows_none_of_it() {
        let Ok(which) = std::env::var("HERON_TEST_BROWSER") else { return };
        const ECHO: &str = "canary p&ss+w%rd/\u{e9}-9f3a7c";
        let _page = hold_page();
        super::typed_secrets().lock().unwrap().remember(&crate::login_broker::Secret::new(ECHO.into()));
        let router = axum::Router::new().route(
            "/",
            axum::routing::get(|| async {
                axum::response::Html(
                    r##"<!doctype html><meta charset="utf-8"><title>Echo</title><form><input name="pw"></form><a id="l" href="#">Again</a><button id="b">b</button><input id="v"><p id="t"></p>
                    <script>const q = new URLSearchParams(location.search).get('pw') || '';
                    document.getElementById('l').href = '/next?u=' + encodeURIComponent('/?pw=' + encodeURIComponent(q));
                    document.getElementById('b').textContent = 'x'.repeat(70) + ' ' + q;
                    document.getElementById('v').value = 'y'.repeat(50) + ' ' + q;
                    document.getElementById('t').textContent = 'You typed ' + q;</script>"##,
                )
            }),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, router).await.unwrap() });
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        if which != "1" {
            cfg.agent.browser = which;
        }
        let mut b = super::start(&cfg).await.unwrap();
        b.conn.call("Page.navigate", serde_json::json!({"url": format!("{base}/")})).await.unwrap();
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
        let send = format!("document.forms[0].pw.value = {}; document.forms[0].submit(); 'sent'", serde_json::to_string(ECHO).unwrap());
        b.conn.eval(&send).await.unwrap();
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
        let raw = b.conn.eval("location.href + document.body.innerText").await.unwrap();
        assert!(raw.as_str().unwrap().contains("?pw=canary+p") && raw.as_str().unwrap().contains(ECHO), "the page did echo it: {raw}");
        let page = super::look(&mut b, 6000).await.unwrap();
        for part in ["canary", "p&ss", "p%26ss", "9f3a7c"] {
            assert!(!page.contains(part), "{part} is shown: {page}");
        }
        assert!(page.contains(&format!("Address: {base}/[redacted]")) && page.contains("You typed [redacted]"), "{page}");
        // The link's address is not kept either, so an approval to follow it cannot show it.
        assert!(super::last_seen().lock().unwrap().iter().all(|e| !e.href.contains("canary")));
        if let Some(mut child) = b.child.take() {
            let _ = child.kill().await;
        }
    }

    #[test]
    fn a_purchase_click_asks_even_when_unrestricted() {
        use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
        let _page = hold_page();
        *super::last_seen().lock().unwrap() = vec![super::Element { id: 8, kind: "button".into(), label: "Buy now".into(), href: String::new(), auto: String::new(), page: String::new() }];
        let click = super::tools().into_iter().find(|t| t.name == "browser_click").unwrap();
        let args = serde_json::json!({"id": 8});
        let ctx = crate::permissions::test_ctx(false);
        assert_eq!((click.risk)(&args, &ctx), Effect::SensitiveWrite);
        let policy = Policy::new(Mode::Yolo, &["*".into(), "browser_click:*".into()], &[]);
        let verdict = policy.decide(&Call { tool: "browser_click", summary: "click button \"Buy now\"", effect: Effect::SensitiveWrite, read_target: None }, &ctx);
        assert_eq!(verdict, Verdict::Ask);
    }

    #[test]
    fn a_click_belongs_to_the_site_of_the_page_it_was_seen_on() {
        let _page = hold_page();
        let args = serde_json::json!({"id": 9});
        let show = |page: &str, kind: &str, href: &str| {
            *super::last_seen().lock().unwrap() = vec![super::Element { id: 9, kind: kind.into(), label: "Buy now".into(), href: href.into(), auto: String::new(), page: super::page_origin(page) }];
            crate::always::site_of("browser_click", &args)
        };
        assert_eq!(show("https://Shop.example/cart?x=1", "button", "").as_deref(), Some("shop.example"));
        let on_shop = crate::capability_gate::target_of("browser_click", &args);
        assert_eq!(show("https://shop.example:8443/", "button", "").as_deref(), Some("shop.example:8443"));
        assert_ne!(crate::capability_gate::target_of("browser_click", &args), on_shop, "a yes for the button on one site is not one for another's");
        assert_eq!(show("https://shop.example/", "link", "https://shop.example/pay").as_deref(), Some("shop.example"));
        assert_eq!(show("https://shop.example/", "link", "https://pay.example/"), None, "a link that leads elsewhere");
        for page in ["http://shop.example/", "about:blank", "file:///a.html", ""] {
            assert_eq!(show(page, "button", ""), None, "{page}");
        }
        super::last_seen().lock().unwrap().clear();
        assert_eq!(crate::always::site_of("browser_click", &args), None, "nothing known about the number");
    }

    #[test]
    fn session_cookies_are_carried_as_session_cookies() {
        let got = serde_json::json!([
            {"name": "sid", "value": "abc", "domain": ".example.com", "path": "/", "expires": -1, "size": 6, "httpOnly": true, "secure": true, "session": true, "sameSite": "Lax", "priority": "Medium", "sourceScheme": "Secure", "sourcePort": 443},
            {"name": "pref", "value": "1", "domain": "example.com", "path": "/a", "expires": 1900000000.5, "httpOnly": false, "secure": false, "session": false},
            {"name": "broken"}
        ]);
        let params = super::cookie_params(&got);
        let params = params.as_array().unwrap();
        assert_eq!(params.len(), 2, "a cookie without a value or domain is skipped");
        assert_eq!(params[0]["name"], "sid");
        assert!(params[0].get("expires").is_none(), "a session cookie stays a session cookie");
        assert!(params[0].get("size").is_none() && params[0].get("session").is_none(), "only CookieParam fields are sent");
        assert_eq!(params[0]["sameSite"], "Lax");
        assert_eq!(params[0]["httpOnly"], true);
        assert_eq!(params[1]["expires"], 1900000000.5);
        assert_eq!(params[1]["path"], "/a");
    }

    #[test]
    fn a_new_browser_is_headless_minimized_or_shown_as_configured() {
        use super::{window_for, Window};
        let mut cfg = crate::config::Config::default();
        assert_eq!(window_for(&cfg, false), Window::Headless);
        assert_eq!(window_for(&cfg, true), Window::Shown, "the owner's handoff always shows a window");
        cfg.agent.browser_minimized = true;
        assert_eq!(window_for(&cfg, false), Window::Minimized);
        cfg.agent.browser_visible = true;
        assert_eq!(window_for(&cfg, false), Window::Shown);
    }

    #[tokio::test]
    #[allow(clippy::await_holding_lock)] // a failed restart clears the shared page list; hold it
    async fn a_failed_handoff_leaves_no_wait_and_keeps_taint() {
        use crate::capability_gate::{harness_token, scope};
        let _page = hold_page();
        use crate::permissions::Effect;
        let dir = tempfile::tempdir().unwrap();
        let mut ctx = crate::permissions::test_ctx(true);
        let mut cfg = crate::config::Config { home: dir.path().to_path_buf(), ..Default::default() };
        cfg.agent.browser = "off".into();
        ctx.cfg = std::sync::Arc::new(cfg);
        ctx.session_id = "handoff-test".into();
        let bad = serde_json::json!({"reason": "solve it for me"});
        assert!(super::handoff_tool(&bad, &ctx).await.unwrap_err().to_string().contains("reason must be"));
        let args = serde_json::json!({"reason": "captcha"});
        assert!(super::handoff_tool(&args, &ctx).await.unwrap_err().to_string().contains("no approved capability"));
        let token = harness_token(&ctx, "browser_handoff", &args, Effect::Privileged).unwrap();
        let err = scope(token, super::handoff_tool(&args, &ctx)).await.unwrap_err().to_string();
        assert!(err.contains("no browser"), "{err}");
        assert!(!super::owner_has_window(), "a handoff that could not show a window does not hold the browser");
        assert!(crate::browser_wait::current().is_none_or(|w| w.session_id != "handoff-test"));
        assert!(ctx.tainted.load(std::sync::atomic::Ordering::SeqCst));
        let summary = (super::tools().into_iter().find(|t| t.name == "browser_handoff").unwrap().summary)(&args);
        assert_eq!(summary, "hand the browser window to the owner for a CAPTCHA");
    }

    #[test]
    fn the_owner_window_stops_driving_until_it_is_handed_back() {
        struct Clear;
        impl Drop for Clear {
            fn drop(&mut self) {
                super::mark_owner_window(false);
            }
        }
        let _clear = Clear;
        assert!(super::refuse_while_owner().is_ok());
        super::mark_owner_window(true);
        let err = super::refuse_while_owner().unwrap_err().to_string();
        assert!(err.contains("owner has the browser window"));
        super::mark_owner_window(false);
        assert!(!super::owner_has_window());
        assert!(super::refuse_while_owner().is_ok());
    }

    #[test]
    fn handing_over_the_window_asks_after_outside_content_and_is_refused_when_read_only() {
        use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
        let hand = super::tools().into_iter().find(|t| t.name == "browser_handoff").unwrap();
        let args = serde_json::json!({});
        let clean = crate::permissions::test_ctx(false);
        let tainted = crate::permissions::test_ctx(true);
        assert_eq!((hand.risk)(&args, &clean), Effect::Privileged);
        let summary = (hand.summary)(&args);
        assert!(!summary.to_ascii_lowercase().contains("password"));
        let readonly = Policy::new(Mode::ReadOnly, &["*".into()], &[]).decide(&Call { tool: "browser_handoff", summary: &summary, effect: Effect::Privileged, read_target: None }, &clean);
        assert!(matches!(readonly, Verdict::Deny(_)), "{readonly:?}");
        let asked = Policy::new(Mode::Yolo, &["*".into()], &[]).decide(&Call { tool: "browser_handoff", summary: &summary, effect: Effect::Privileged, read_target: None }, &tainted);
        assert_eq!(asked, Verdict::Ask);
        let ask_mode = Policy::new(Mode::Ask, &["*".into()], &[]).decide(&Call { tool: "browser_handoff", summary: &summary, effect: Effect::Privileged, read_target: None }, &clean);
        assert_eq!(ask_mode, Verdict::Ask);
    }
}

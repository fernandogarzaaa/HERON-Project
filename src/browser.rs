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
//! - Internal addresses are refused before navigating and again after any redirect; downloads are off.
//!
//! The browser is spoken to over the Chrome DevTools Protocol on a local WebSocket.

use crate::config::Config;
use crate::permissions::{check_url, url_host_obviously_local, Effect};
use crate::tools::{arg_str, opt_i64, schema, FnTool, ToolCtx};
use anyhow::{anyhow, bail, Context, Result};
use futures_util::{SinkExt, StreamExt};
use serde_json::{json, Value};
use std::collections::HashMap;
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

struct Conn {
    out: mpsc::UnboundedSender<String>,
    waiting: Waiting,
    next: AtomicU64,
    /// The page (tab) all commands go to, once attached.
    page: Mutex<String>,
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
            }
            // The browser went away: nobody will answer what is still waiting.
            for (_, tx) in routes.lock().unwrap().drain() {
                let _ = tx.send(Err("the browser closed".into()));
            }
        });
        Ok(Arc::new(Conn { out, waiting, next: AtomicU64::new(1), page: Default::default() }))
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
}

struct Live {
    conn: Arc<Conn>,
    /// The browser process, when this Heron started it (not when it found one already running).
    child: Option<tokio::process::Child>,
    used: Instant,
    opened: bool,
}

fn live() -> &'static tokio::sync::Mutex<Option<Live>> {
    static LIVE: OnceLock<tokio::sync::Mutex<Option<Live>>> = OnceLock::new();
    LIVE.get_or_init(Default::default)
}

/// What was on the page at the last look, for describing a click before it happens.
fn last_seen() -> &'static Mutex<Vec<Element>> {
    static SEEN: OnceLock<Mutex<Vec<Element>>> = OnceLock::new();
    SEEN.get_or_init(Default::default)
}

fn element(args: &Value) -> Option<Element> {
    let id = args.get("id").and_then(|i| i.as_i64())?;
    last_seen().lock().unwrap().iter().find(|e| e.id == id).cloned()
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
            return attach(conn, None).await;
        }
        let _ = std::fs::remove_file(profile.join("DevToolsActivePort"));
    }
    let mut cmd = tokio::process::Command::new(&program);
    cmd.arg("--remote-debugging-port=0")
        .arg(format!("--user-data-dir={}", profile.display()))
        .args(["--no-first-run", "--no-default-browser-check", "--disable-sync", "--mute-audio", "--window-size=1280,900", "--disable-features=Translate,MediaRouter"]);
    if !cfg.agent.browser_visible && !owner_has_window() {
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
        if let Some(url) = listening(&profile) {
            match Conn::connect(&url).await {
                Ok(conn) => break conn,
                Err(_) => tokio::time::sleep(Duration::from_millis(200)).await,
            }
        } else {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    };
    attach(conn, Some(child)).await
}

#[cfg(unix)]
fn is_root() -> bool {
    unsafe { libc::geteuid() == 0 }
}

async fn attach(conn: Arc<Conn>, child: Option<tokio::process::Child>) -> Result<Live> {
    let target = conn.call("Target.createTarget", json!({"url": "about:blank"})).await?;
    let target_id = target["targetId"].as_str().ok_or_else(|| anyhow!("the browser did not open a page"))?;
    let attached = conn.call("Target.attachToTarget", json!({"targetId": target_id, "flatten": true})).await?;
    *conn.page.lock().unwrap() = attached["sessionId"].as_str().unwrap_or("").to_string();
    conn.call("Page.enable", json!({})).await?;
    conn.call("Runtime.enable", json!({})).await?;
    // Nothing is saved to disk on a page's say-so.
    let _ = conn.call("Browser.setDownloadBehavior", json!({"behavior": "deny"})).await;
    Ok(Live { conn, child, used: Instant::now(), opened: false })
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

/// The owner has the window. Heron must not click, type, or navigate until they hand it back.
static OWNER_WINDOW: AtomicBool = AtomicBool::new(false);

pub fn owner_has_window() -> bool {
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
    OWNER_WINDOW.store(on, Ordering::SeqCst);
}

/// Stop driving and open a visible window on the page that was open. The caller pauses the agent.
pub async fn hand_to_owner(cfg: &Config) -> Result<String> {
    mark_owner_window(true);
    let url = {
        let guard = live().lock().await;
        match guard.as_ref() {
            Some(b) => b.conn.eval("location.href").await.ok().and_then(|v| v.as_str().filter(|s| !s.is_empty()).map(str::to_string)),
            None => None,
        }
    };
    shutdown().await;
    match start(cfg).await {
        Ok(mut started) => {
            if let Some(raw) = url.as_deref() {
                if let Ok(parsed) = url::Url::parse(raw) {
                    if matches!(parsed.scheme(), "http" | "https") && (local_allowed() || !url_host_obviously_local(&parsed)) {
                        let _ = navigate(&mut started, &parsed).await;
                    }
                }
            }
            *live().lock().await = Some(started);
            Ok(url.unwrap_or_else(|| "about:blank".into()))
        }
        Err(e) => {
            mark_owner_window(false);
            Err(e)
        }
    }
}

/// The owner is done. Heron may drive the same window again. This does not unpause by itself.
pub async fn return_from_owner() {
    mark_owner_window(false);
}

async fn with_browser<T, F>(ctx: &ToolCtx, work: F) -> Result<T>
where
    F: for<'a> FnOnce(&'a mut Live) -> futures_util::future::BoxFuture<'a, Result<T>>,
{
    refuse_while_owner()?;
    let mut guard = live().lock().await;
    if guard.is_none() {
        *guard = Some(start(&ctx.cfg).await?);
        // Do not leave a browser running for ever once it is no longer being used.
        tokio::spawn(async {
            loop {
                tokio::time::sleep(Duration::from_secs(60)).await;
                let idle = match live().lock().await.as_ref() {
                    Some(b) => b.used.elapsed() > IDLE,
                    None => return,
                };
                if idle {
                    shutdown().await;
                    return;
                }
            }
        });
    }
    let b = guard.as_mut().unwrap();
    b.used = Instant::now();
    let out = work(b).await;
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
    let r = b.conn.call("Page.navigate", json!({"url": url.as_str()})).await?;
    if let Some(problem) = r.get("errorText").and_then(|e| e.as_str()).filter(|e| !e.is_empty()) {
        bail!("the page could not be opened ({problem})");
    }
    b.opened = true;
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
    let here = b.conn.eval("location.href").await.ok().and_then(|v| v.as_str().map(str::to_string)).unwrap_or_default();
    if let Ok(url) = url::Url::parse(&here) {
        if matches!(url.scheme(), "http" | "https") && !local_allowed() && url_host_obviously_local(&url) {
            let _ = b.conn.call("Page.navigate", json!({"url": "about:blank"})).await;
            bail!("the page led to a local/internal address ({}), so it was closed", url.host_str().unwrap_or(""));
        }
    }
    Ok(())
}

/// Number what can be clicked or filled in, and collect the page's text.
const LOOK: &str = r#"(() => {
  const shown = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  document.querySelectorAll('[data-heron-id]').forEach(e => e.removeAttribute('data-heron-id'));
  const out = []; let n = 0, more = 0;
  for (const el of document.querySelectorAll('a[href], button, input, select, textarea, [role=button], [role=link], [contenteditable=true], summary')) {
    if (!shown(el) || el.disabled || (el.tagName === 'INPUT' && el.type === 'hidden')) continue;
    if (n >= LIMIT) { more++; continue; }
    n++; el.setAttribute('data-heron-id', n);
    const tag = el.tagName.toLowerCase();
    const kind = tag === 'a' ? 'link' : tag === 'input' ? (['submit', 'button', 'reset', 'image'].includes(el.type) ? 'button' : el.type === 'checkbox' || el.type === 'radio' ? el.type : 'field') : tag === 'textarea' ? 'field' : tag === 'select' ? 'choice' : el.isContentEditable ? 'field' : el.getAttribute('role') === 'link' ? 'button' : 'button';
    const secret = el.type === 'password';
    const text = (el.innerText || (kind === 'button' ? el.value : '') || el.getAttribute('aria-label') || el.placeholder || el.name || el.title || el.alt || '').trim().replace(/\s+/g, ' ').slice(0, 80);
    const value = secret ? '' : kind === 'field' ? (el.value || '').slice(0, 60) : kind === 'choice' ? ((el.selectedOptions[0] || {}).text || '') : (kind === 'checkbox' || kind === 'radio') ? (el.checked ? 'on' : 'off') : '';
    const auto = (el.getAttribute('autocomplete') || '').slice(0, 64);
    out.push({ id: n, kind: secret ? 'password field' : kind, label: text, href: tag === 'a' ? el.href : '', value, auto });
  }
  return JSON.stringify({ title: document.title, url: location.href, text: document.body ? document.body.innerText : '', elements: out, more });
})()"#;

async fn look(b: &mut Live, max_chars: usize) -> Result<String> {
    let raw = b.conn.eval(&LOOK.replace("LIMIT", &MAX_ELEMENTS.to_string())).await?;
    let page: Value = serde_json::from_str(raw.as_str().unwrap_or("{}")).unwrap_or_default();
    let mut seen = vec![];
    let mut lines = vec![];
    for e in page["elements"].as_array().cloned().unwrap_or_default() {
        let el = Element { id: e["id"].as_i64().unwrap_or(0), kind: e["kind"].as_str().unwrap_or("").to_string(), label: e["label"].as_str().unwrap_or("").to_string(), href: e["href"].as_str().unwrap_or("").to_string(), auto: e["auto"].as_str().unwrap_or("").to_string() };
        let mut line = format!("[{}] {} \"{}\"", el.id, el.kind, el.label);
        if el.kind == "link" && !el.href.is_empty() {
            line.push_str(&format!(" -> {}", el.href));
        }
        if let Some(v) = e["value"].as_str().filter(|v| !v.is_empty()) {
            line.push_str(&format!(" (now: {v})"));
        }
        lines.push(line);
        seen.push(el);
    }
    *last_seen().lock().unwrap() = seen;
    let more = page["more"].as_i64().unwrap_or(0);
    let text = page["text"].as_str().unwrap_or("").trim();
    let text: String = text.lines().map(str::trim_end).filter(|l| !l.trim().is_empty()).collect::<Vec<_>>().join("\n");
    Ok(format!(
        "Page: {}\nAddress: {}\n\n{}\n\nOn this page you can use (by number, with browser_click or browser_type):\n{}{}",
        page["title"].as_str().unwrap_or(""),
        page["url"].as_str().unwrap_or(""),
        if text.is_empty() { "(the page shows no text)".to_string() } else { crate::util::truncate_middle(&text, max_chars) },
        if lines.is_empty() { "(nothing)".to_string() } else { lines.join("\n") },
        if more > 0 { format!("\n({more} more are not listed)") } else { String::new() },
    ))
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
            if !b.opened {
                bail!("no page is open yet. Open one with browser_open first");
            }
            look(b, limit).await
        })
    })
    .await
}

fn find_script(id: i64, then: &str) -> String {
    format!("(() => {{ const el = document.querySelector('[data-heron-id=\"{id}\"]'); if (!el) return 'gone'; {then} }})()")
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
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_click", args), ctx)?;
    with_browser(ctx, |b| {
        Box::pin(async move {
            if !b.opened {
                bail!("no page is open yet. Open one with browser_open first");
            }
            if let Some(url) = link {
                goto(permit, b, &url).await?;
                return look(b, limit).await;
            }
            permit.ensure(crate::capability_gate::ActionKind::Browser)?;
            let at = b.conn.eval(&find_script(id, "el.scrollIntoView({block: 'center', inline: 'center'}); const r = el.getBoundingClientRect(); return JSON.stringify({x: r.left + r.width / 2, y: r.top + r.height / 2});")).await?;
            let at = at.as_str().unwrap_or("gone");
            if at == "gone" {
                bail!("{GONE}");
            }
            let at: Value = serde_json::from_str(at)?;
            let (x, y) = (at["x"].as_f64().unwrap_or(0.0), at["y"].as_f64().unwrap_or(0.0));
            b.conn.call("Input.dispatchMouseEvent", json!({"type": "mouseMoved", "x": x, "y": y})).await?;
            b.conn.call("Input.dispatchMouseEvent", json!({"type": "mousePressed", "x": x, "y": y, "button": "left", "clickCount": 1})).await?;
            b.conn.call("Input.dispatchMouseEvent", json!({"type": "mouseReleased", "x": x, "y": y, "button": "left", "clickCount": 1})).await?;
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

/// Type `text` into field `id`. The caller redacts `text` from whatever this returns.
async fn type_text(permit: crate::capability_gate::Permit, id: i64, text: &str, submit: bool, ctx: &ToolCtx, limit: usize) -> Result<String> {
    let text = text.to_string();
    with_browser(ctx, |b| {
        Box::pin(async move {
            permit.ensure(crate::capability_gate::ActionKind::Browser)?;
            if !b.opened {
                bail!("no page is open yet. Open one with browser_open first");
            }
            let wanted = serde_json::to_string(&text)?;
            // A list of choices is set by picking the option with that text; anything else is typed into.
            let prepared = b
                .conn
                .eval(&find_script(
                    id,
                    &format!(
                        "el.scrollIntoView({{block: 'center'}}); if (el.tagName === 'SELECT') {{ const want = {wanted}.trim().toLowerCase(); const o = [...el.options].find(o => o.text.trim().toLowerCase() === want || o.value.toLowerCase() === want); if (!o) return 'no such choice: ' + [...el.options].map(o => o.text.trim()).join(', '); el.value = o.value; el.dispatchEvent(new Event('input', {{bubbles: true}})); el.dispatchEvent(new Event('change', {{bubbles: true}})); return 'chosen'; }} el.focus(); if (el.select) el.select(); return 'ready';"
                    ),
                ))
                .await?;
            match prepared.as_str().unwrap_or("gone") {
                "gone" => bail!("{GONE}"),
                "chosen" => {}
                "ready" => {
                    b.conn.call("Input.insertText", json!({"text": text})).await?;
                }
                other => bail!("{other}"),
            }
            if submit {
                let enter = json!({"key": "Enter", "code": "Enter", "windowsVirtualKeyCode": 13, "nativeVirtualKeyCode": 13});
                let mut down = enter.clone();
                down["type"] = "keyDown".into();
                down["text"] = "\r".into();
                b.conn.call("Input.dispatchKeyEvent", down).await?;
                let mut up = enter;
                up["type"] = "keyUp".into();
                b.conn.call("Input.dispatchKeyEvent", up).await?;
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
                None => format!("Click the {} on the page open in the browser", describe(a)),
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
            name: "browser_fill_login",
            description: "Fill a username or password field from the macOS Keychain or the 1Password CLI. Pass the field number from browser_read and the account name (a site or item title). Do not pass the secret. Card fields are refused. Heron asks before typing.",
            parameters: schema(json!({"id": {"type": "integer"}, "account": {"type": "string", "description": "Keychain service or 1Password item title. Not the secret."}, "field": {"type": "string", "enum": ["username", "password"]}}), &["id", "account"]),
            summary: |a| format!("fill {} for {}", a.get("field").and_then(|v| v.as_str()).unwrap_or("password"), crate::login_fill::account_label(a.get("account").and_then(|v| v.as_str()).unwrap_or(""))),
            risk: |_, _| Effect::SensitiveWrite,
            detail: Some(|a, _| format!("Fill the {} for {} from the Keychain or 1Password. The secret is not shown.", a.get("field").and_then(|v| v.as_str()).unwrap_or("password"), crate::login_fill::account_label(a.get("account").and_then(|v| v.as_str()).unwrap_or("")))),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(fill_login(a, c)),
        },
        FnTool {
            name: "browser_handoff",
            description: "Stop driving the browser and give the owner the window. Heron pauses and does not click, type, or navigate until the owner takes the window back. Use this when the owner should sign in, pay, or look for themselves.",
            parameters: schema(json!({}), &[]),
            summary: |_| "hand the browser window to the owner".into(),
            risk: |_, _| Effect::Privileged,
            detail: Some(|_, _| "Stop driving the browser, show its window, and pause Heron. The secret and the page are not copied into this request.".into()),
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(handoff_tool(a, c)),
        },
    ]
}

async fn handoff_tool(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_handoff", args), ctx)?;
    permit.ensure(crate::capability_gate::ActionKind::Browser)?;
    let address = hand_to_owner(&ctx.cfg).await?;
    if ctx.store.kv_get("paused").as_deref() != Some("1") {
        ctx.store.kv_set("paused", "1")?;
        ctx.store.kv_set("browser_handoff_paused", "1")?;
    }
    let shown = crate::util::preview(&address, 120);
    Ok(format!("The owner has the browser window and Heron is paused. It is not driving the browser.\nAddress: {shown}"))
}

async fn fill_login(args: &Value, ctx: &ToolCtx) -> Result<String> {
    crate::login_fill::reject_secret_args(args).map_err(|e| anyhow!(e))?;
    let id = args.get("id").and_then(|i| i.as_i64()).ok_or_else(|| anyhow!("'id' (the number shown next to the field) is required"))?;
    let account = crate::login_fill::check_account(arg_str(args, "account")?).map_err(|e| anyhow!(e))?;
    let field = crate::login_fill::login_field(args.get("field").and_then(|v| v.as_str())).map_err(|e| anyhow!(e))?;
    let Some(el) = element(args) else { bail!("That item is not on the latest page. Read the page again.") };
    crate::login_fill::fill_allowed(&el.kind, &el.auto, field).map_err(|e| anyhow!(e))?;
    let login = tokio::task::spawn_blocking({
        let account = account.clone();
        move || crate::login_fill::read_login(&account)
    })
    .await
    .map_err(|e| anyhow!("the login lookup stopped: {e}"))?
    .map_err(|e| anyhow!(e))?;
    let secret = crate::login_fill::value_for(&login, field).map_err(|e| anyhow!(e))?.to_string();
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of("browser_fill_login", args), ctx)?;
    let page = match type_text(permit, id, &secret, false, ctx, max_chars(args)).await {
        Ok(page) => page,
        Err(e) => bail!("{}", crate::login_fill::redact(&format!("{e:#}"), &secret)),
    };
    Ok(crate::login_fill::filled_note(&account, field, &page, &secret))
}

#[cfg(test)]
mod tests {
    /// The page list is process-wide. These tests must not replace it under each other.
    fn hold_page() -> std::sync::MutexGuard<'static, ()> {
        static LOCK: std::sync::OnceLock<std::sync::Mutex<()>> = std::sync::OnceLock::new();
        LOCK.get_or_init(|| std::sync::Mutex::new(())).lock().unwrap_or_else(|e| e.into_inner())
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
        *super::last_seen().lock().unwrap() = vec![super::Element { id: 3, kind: "link".into(), label: "Docs".into(), href: "https://example.com/docs".into(), auto: String::new() }];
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

    #[test]
    fn a_saved_login_is_asked_about_and_the_secret_is_not_in_the_approval() {
        use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
        let _page = hold_page();
        const SECRET: &str = "s3cret-from-the-vault";
        *super::last_seen().lock().unwrap() = vec![super::Element { id: 4, kind: "password field".into(), label: "Password".into(), href: String::new(), auto: "current-password".into() }];
        let typed = super::tools().into_iter().find(|t| t.name == "browser_type").unwrap();
        let fill = super::tools().into_iter().find(|t| t.name == "browser_fill_login").unwrap();
        let typed_args = serde_json::json!({"id": 4, "text": SECRET});
        let fill_args = serde_json::json!({"id": 4, "account": "example.com", "password": SECRET});
        let ctx = crate::permissions::test_ctx(false);
        assert_eq!((typed.risk)(&typed_args, &ctx), Effect::SensitiveWrite);
        assert_eq!((fill.risk)(&fill_args, &ctx), Effect::SensitiveWrite);
        let typed_summary = (typed.summary)(&typed_args);
        let fill_summary = (fill.summary)(&fill_args);
        let typed_detail = (typed.detail.unwrap())(&typed_args, &ctx);
        let fill_detail = (fill.detail.unwrap())(&fill_args, &ctx);
        for text in [typed_summary.as_str(), fill_summary.as_str(), typed_detail.as_str(), fill_detail.as_str()] {
            assert!(!text.contains(SECRET), "{text}");
        }
        assert!(fill_summary.contains("example.com"));
        for mode in [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo] {
            let policy = Policy::new(mode, &["*".into(), "browser_fill_login:*".into()], &[]);
            let verdict = policy.decide(&Call { tool: "browser_fill_login", summary: &fill_summary, effect: Effect::SensitiveWrite, read_target: None }, &ctx);
            let expect = if mode == Mode::ReadOnly { Verdict::Deny("read-only mode: this action would change something. Switch mode to allow it.".into()) } else { Verdict::Ask };
            assert_eq!(verdict, expect, "{mode:?}");
        }
    }

    #[test]
    fn a_purchase_click_asks_even_when_unrestricted() {
        use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
        let _page = hold_page();
        *super::last_seen().lock().unwrap() = vec![super::Element { id: 8, kind: "button".into(), label: "Buy now".into(), href: String::new(), auto: String::new() }];
        let click = super::tools().into_iter().find(|t| t.name == "browser_click").unwrap();
        let args = serde_json::json!({"id": 8});
        let ctx = crate::permissions::test_ctx(false);
        assert_eq!((click.risk)(&args, &ctx), Effect::SensitiveWrite);
        let policy = Policy::new(Mode::Yolo, &["*".into(), "browser_click:*".into()], &[]);
        let verdict = policy.decide(&Call { tool: "browser_click", summary: "click button \"Buy now\"", effect: Effect::SensitiveWrite, read_target: None }, &ctx);
        assert_eq!(verdict, Verdict::Ask);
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

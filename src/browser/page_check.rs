//! `page_check`: look at a page of a server this conversation started, and say what is wrong with it.
//!
//! - Each check is a fresh browser with an empty profile that is deleted afterwards. It has no logins
//!   and never touches the browser the owner may be using.
//! - The browser can reach the servers of this conversation and nothing else: not Heron's own API, not
//!   another program on this computer, not the internet. The network filter that commands run behind
//!   refuses the rest, so what the page shows is the project's own, like a file in it.
//! - `load_from` opens named public hosts, for a page that takes a library or a font from a CDN. What
//!   the page shows then counts as outside content.

use super::*;
use crate::llm::ImagePart;
use crate::tools::dev_server::{self, Server};
use base64::Engine;
use std::collections::{BTreeSet, HashSet};

pub const TOOL: &str = "page_check";
/// Longest wait for a page to stop loading.
const SETTLE: Duration = Duration::from_secs(10);
/// No request for this long counts as loaded.
const QUIET: Duration = Duration::from_millis(500);
const WHOLE_CHECK: Duration = Duration::from_secs(90);
const MAX_STEPS: usize = 12;
const MAX_PROBLEMS: usize = 25;
/// The number a step's item gets, above every number [`LOOK`] gives here.
const STEP_ITEM: i64 = 1_000_000;

/// What the page did while it was open.
#[derive(Default)]
struct Seen {
    loading: HashSet<String>,
    urls: HashMap<String, String>,
    last: Option<Instant>,
    status: Option<i64>,
    problems: Vec<String>,
    more: usize,
    blocked: BTreeSet<String>,
}

impl Seen {
    fn problem(&mut self, text: String) {
        let text = crate::util::preview(&text, 400);
        if self.problems.contains(&text) {
            return;
        }
        if self.problems.len() < MAX_PROBLEMS {
            self.problems.push(text);
        } else {
            self.more += 1;
        }
    }

    fn note(&mut self, event: &Value, own: &[u16]) {
        let p = &event["params"];
        let id = p["requestId"].as_str().unwrap_or("").to_string();
        match event["method"].as_str().unwrap_or("") {
            "Network.requestWillBeSent" => {
                self.last = Some(Instant::now());
                self.urls.insert(id.clone(), p["request"]["url"].as_str().unwrap_or("").to_string());
                // A stream stays open for as long as the page does.
                if p["type"] != "EventSource" {
                    self.loading.insert(id);
                }
            }
            "Network.responseReceived" => {
                let status = p["response"]["status"].as_i64().unwrap_or(0);
                if p["type"] == "Document" && self.status.is_none() {
                    self.status = Some(status);
                }
                // Browsers ask for an icon whether or not the project has one.
                if status >= 400 && !p["response"]["url"].as_str().is_some_and(|u| u.ends_with("/favicon.ico")) {
                    self.problem(format!("{} answered {status}", p["response"]["url"].as_str().unwrap_or("a request")));
                }
            }
            "Network.loadingFinished" => {
                self.last = Some(Instant::now());
                self.loading.remove(&id);
            }
            "Network.loadingFailed" => {
                self.last = Some(Instant::now());
                self.loading.remove(&id);
                if p["canceled"].as_bool().unwrap_or(false) {
                    return;
                }
                let url = self.urls.get(&id).cloned().unwrap_or_default();
                match url::Url::parse(&url).ok().filter(|u| !is_own(u, own)).and_then(|u| u.host_str().map(str::to_string)) {
                    Some(host) => {
                        self.blocked.insert(host);
                    }
                    None => self.problem(format!("{url} did not load ({})", p["errorText"].as_str().unwrap_or("failed"))),
                }
            }
            "Runtime.exceptionThrown" => {
                let d = &p["exceptionDetails"];
                let what = d["exception"]["description"].as_str().or(d["text"].as_str()).unwrap_or("a script failed");
                self.problem(format!("script error: {what}"));
            }
            "Runtime.consoleAPICalled" if matches!(p["type"].as_str(), Some("error" | "warning" | "assert")) => {
                let said: Vec<String> = p["args"].as_array().into_iter().flatten().map(|a| a["value"].as_str().map(str::to_string).or(a["description"].as_str().map(str::to_string)).unwrap_or_else(|| a["value"].to_string())).collect();
                self.problem(format!("console {}: {}", p["type"].as_str().unwrap_or(""), said.join(" ")));
            }
            // A page that failed to load is already in the list, with its address.
            "Log.entryAdded" if p["entry"]["level"] == "error" && p["entry"]["source"] != "network" => {
                self.problem(format!("browser error: {}", p["entry"]["text"].as_str().unwrap_or("")));
            }
            _ => {}
        }
    }
}

fn is_own(url: &url::Url, own: &[u16]) -> bool {
    matches!(url.host_str(), Some("localhost" | "127.0.0.1" | "[::1]")) && url.port_or_known_default().is_some_and(|p| own.contains(&p))
}

/// The switches that let the browser reach `own` ports directly and send everything else to the
/// filter. `<-loopback>` takes away the exception browsers make for this computer.
fn network_switches(own: &[u16], filter: u16) -> Vec<String> {
    let mut direct = vec!["<-loopback>".to_string()];
    for p in own {
        direct.extend(["localhost", "127.0.0.1", "[::1]"].map(|h| format!("{h}:{p}")));
    }
    vec![
        format!("--proxy-server=http://127.0.0.1:{filter}"),
        format!("--proxy-bypass-list={}", direct.join(";")),
        // Calls between browsers would otherwise go around the filter.
        "--force-webrtc-ip-handling-policy=disable_non_proxied_udp".into(),
        "--disable-background-networking".into(),
        "--disable-component-update".into(),
    ]
}

/// A step's item: by its visible name (whole, then part of it), or by a CSS selector.
const FIND: &str = r#"(want => {
  const shown = el => { const r = el.getBoundingClientRect(); const s = getComputedStyle(el); return r.width > 0 && r.height > 0 && s.visibility !== 'hidden' && s.display !== 'none'; };
  const names = el => [el.labels && el.labels[0] && el.labels[0].innerText, el.innerText, el.tagName === 'INPUT' && ['submit', 'button', 'reset'].includes(el.type) ? el.value : '', el.getAttribute('aria-label'), el.placeholder, el.name, el.title, el.alt].filter(Boolean).map(t => t.trim().replace(/\s+/g, ' ').toLowerCase());
  const all = [...document.querySelectorAll('a[href], button, input, select, textarea, [role], [contenteditable=true], summary, label, [onclick], [tabindex]')].filter(shown);
  const w = want.trim().replace(/\s+/g, ' ').toLowerCase();
  let el = all.find(e => names(e).some(n => n === w)) || all.find(e => names(e).some(n => n.includes(w)));
  if (!el) { try { el = [...document.querySelectorAll(want)].find(shown); } catch (_) {} }
  if (!el) { el = [...document.querySelectorAll('body *')].filter(shown).reverse().find(e => (e.innerText || '').trim().replace(/\s+/g, ' ').toLowerCase() === w); }
  if (!el) return 'gone';
  document.querySelectorAll('[data-heron-id="ITEM"]').forEach(e => e.removeAttribute('data-heron-id'));
  el.setAttribute('data-heron-id', 'ITEM');
  if (el.disabled) return 'disabled';
  el.scrollIntoView({block: 'center', inline: 'center', behavior: 'instant'}); const r = el.getBoundingClientRect();
  return JSON.stringify({x: r.left + r.width / 2, y: r.top + r.height / 2});
})(WANT)"#;

struct Page {
    conn: Arc<Conn>,
    child: tokio::process::Child,
    seen: Arc<Mutex<Seen>>,
    folder: PathBuf,
}

impl Drop for Page {
    fn drop(&mut self) {
        let _ = self.child.start_kill();
        remove_for_good(std::mem::take(&mut self.folder));
    }
}

/// Deletes a closed browser's folder. Its helper processes outlive the browser for a moment and can
/// put the folder back, so it counts as deleted once it has stayed away for a second.
fn remove_for_good(folder: PathBuf) {
    std::thread::spawn(move || {
        let mut gone = 0;
        for _ in 0..40 {
            let _ = std::fs::remove_dir_all(&folder);
            std::thread::sleep(Duration::from_millis(250));
            gone = if folder.exists() { 0 } else { gone + 1 };
            if gone == 4 {
                return;
            }
        }
    });
}

impl Page {
    async fn start(ctx: &ToolCtx, own: Vec<u16>, filter: u16, phone: bool) -> Result<Page> {
        let program = find(&ctx.cfg).ok_or_else(|| anyhow!("no browser was found on this computer"))?;
        let folder = ctx.cfg.home.join("page-check").join(uuid::Uuid::new_v4().simple().to_string());
        std::fs::create_dir_all(&folder)?;
        let started = launch(&program, &folder, true, &network_switches(&own, filter)).await;
        let (conn, child) = match started {
            Ok(started) => started,
            Err(e) => {
                remove_for_good(folder);
                return Err(e);
            }
        };
        let page = Page { conn, child, seen: Default::default(), folder };
        let (tx, mut events) = mpsc::unbounded_channel();
        *page.conn.events.lock().unwrap() = Some(tx);
        let seen = page.seen.clone();
        tokio::spawn(async move {
            while let Some(event) = events.recv().await {
                seen.lock().unwrap().note(&event, &own);
            }
        });
        let c = &page.conn;
        let target = c.call("Target.createTarget", json!({"url": "about:blank"})).await?;
        let attached = c.call("Target.attachToTarget", json!({"targetId": target["targetId"], "flatten": true})).await?;
        *c.page.lock().unwrap() = attached["sessionId"].as_str().unwrap_or("").to_string();
        for part in ["Page.enable", "Runtime.enable", "Network.enable", "Log.enable"] {
            c.call(part, json!({})).await?;
        }
        let _ = c.call("Browser.setDownloadBehavior", json!({"behavior": "deny"})).await;
        let (width, height) = if phone { (390, 844) } else { (1280, 800) };
        c.call("Emulation.setDeviceMetricsOverride", json!({"width": width, "height": height, "deviceScaleFactor": 1, "mobile": phone})).await?;
        Ok(page)
    }

    /// Wait until the page is complete and has stopped loading.
    async fn settle(&self) {
        tokio::time::sleep(Duration::from_millis(200)).await;
        let began = Instant::now();
        while began.elapsed() < SETTLE {
            let quiet = {
                let seen = self.seen.lock().unwrap();
                seen.loading.is_empty() && seen.last.is_none_or(|t| t.elapsed() >= QUIET)
            };
            if quiet && self.conn.eval("document.readyState").await.is_ok_and(|s| s == "complete") {
                return;
            }
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
    }

    async fn find(&self, want: &str) -> Result<(f64, f64)> {
        let script = FIND.replace("ITEM", &STEP_ITEM.to_string()).replace("WANT", &serde_json::to_string(want)?);
        // The page may still be drawing what the last step asked for.
        let began = Instant::now();
        loop {
            let found = self.conn.eval(&script).await?;
            match found.as_str().unwrap_or("gone") {
                "gone" if began.elapsed() < Duration::from_secs(3) => tokio::time::sleep(Duration::from_millis(200)).await,
                "gone" => bail!("nothing visible is called \"{want}\""),
                "disabled" => bail!("\"{want}\" is switched off (disabled)"),
                at => {
                    let at: Value = serde_json::from_str(at)?;
                    return Ok((at["x"].as_f64().unwrap_or(0.0), at["y"].as_f64().unwrap_or(0.0)));
                }
            }
        }
    }

    async fn step(&self, step: &Value) -> Result<String> {
        let (kind, on, text) = parts(step);
        match kind {
            "click" => {
                let (x, y) = self.find(on).await?;
                self.conn.click_at(x, y).await?;
                self.settle().await;
                Ok(format!("clicked \"{on}\""))
            }
            "type" => {
                self.find(on).await?;
                match self.conn.eval(&find_script(STEP_ITEM, &fill_script(&serde_json::to_string(text)?))).await?.as_str().unwrap_or("gone") {
                    "chosen" => {}
                    "ready" => {
                        self.conn.call("Input.insertText", json!({"text": text})).await?;
                    }
                    "gone" => bail!("\"{on}\" is no longer on the page"),
                    other => bail!("{other}"),
                }
                self.settle().await;
                Ok(format!("typed \"{}\" into \"{on}\"", crate::util::preview(text, 60)))
            }
            "press_enter" => {
                self.conn.press_enter().await?;
                self.settle().await;
                Ok("pressed Enter".into())
            }
            "wait" => {
                tokio::time::sleep(Duration::from_secs(2)).await;
                self.settle().await;
                Ok("waited 2 seconds".into())
            }
            other => bail!("'{other}' is not a step (use click, type, press_enter or wait)"),
        }
    }
}

fn parts(step: &Value) -> (&str, &str, &str) {
    let get = |k: &str| step.get(k).and_then(Value::as_str).unwrap_or("");
    (get("do"), get("on"), get("text"))
}

fn steps(args: &Value) -> &[Value] {
    args.get("steps").and_then(Value::as_array).map(Vec::as_slice).unwrap_or_default()
}

fn hosts(args: &Value) -> Vec<String> {
    args.get("load_from").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).map(str::trim).filter(|h| !h.is_empty()).map(str::to_lowercase).collect()
}

/// Whether the page could show something from outside this computer.
pub fn shows_outside_content(args: &Value) -> bool {
    !hosts(args).is_empty()
}

/// The page's address on one of this conversation's servers.
fn address(args: &Value, servers: &[Server]) -> Result<url::Url> {
    let running: Vec<&Server> = servers.iter().filter(|s| s.is_running()).collect();
    let server = match opt_i64(args, "port") {
        Some(port) => running.iter().find(|s| i64::from(s.port) == port),
        None => running.last(),
    };
    let Some(server) = server else {
        bail!("no server of this conversation is running there. Start the project with shell and keep_running first, and pass its port");
    };
    let path = args.get("path").and_then(Value::as_str).unwrap_or("/").trim();
    let base = url::Url::parse(&format!("http://localhost:{}/", server.port))?;
    let url = base.join(path)?;
    if url.origin() != base.origin() {
        bail!("page_check opens only pages of that server. Pass a path such as /settings");
    }
    Ok(url)
}

/// The picture waiting for a conversation's next model call.
fn pictures() -> &'static Mutex<HashMap<String, ImagePart>> {
    static PICTURES: OnceLock<Mutex<HashMap<String, ImagePart>>> = OnceLock::new();
    PICTURES.get_or_init(Default::default)
}

/// Keep the screen of a virtual machine for the conversation's next model call.
pub fn keep_vm_picture(session_id: &str, image: ImagePart) {
    pictures().lock().unwrap_or_else(|e| e.into_inner()).insert(format!("vm:{session_id}"), image);
}

pub fn take_vm_picture(session_id: &str) -> Option<ImagePart> {
    take_picture(&format!("vm:{session_id}"))
}

pub fn take_picture(session_id: &str) -> Option<ImagePart> {
    pictures().lock().unwrap_or_else(|e| e.into_inner()).remove(session_id)
}

/// Stands in the transcript for a picture, which is only ever in memory.
pub const PICTURE: &str = "[picture of the page, as page_check saw it]";
const OLD_PICTURE: &str = "[an earlier picture of the page, no longer attached]";
/// The same for the screen of a virtual machine.
const VM_PICTURE: &str = "[picture of the virtual machine's screen, as vm_gui saw it]";
const OLD_VM_PICTURE: &str = "[an earlier picture of the virtual machine's screen, no longer attached]";

/// Whether a message holds a picture that a tool took, of a page or a virtual machine.
pub fn is_tool_picture(message: &crate::llm::Message) -> bool {
    message.text().contains(PICTURE) || message.text().contains(VM_PICTURE)
}

/// The message that carries a virtual machine's screen to the model. Anything can be on it.
pub fn vm_picture_message(earlier: &mut [crate::llm::Message], image: ImagePart) -> crate::llm::Message {
    message_with(earlier, image, VM_PICTURE, OLD_VM_PICTURE, Some("vm_gui"))
}

/// The message that carries a page's picture to the model. Only the newest one is sent along, so
/// a long round of changes and checks does not pay for every picture again at each step.
pub fn picture_message(earlier: &mut [crate::llm::Message], image: ImagePart, outside: bool) -> crate::llm::Message {
    message_with(earlier, image, PICTURE, OLD_PICTURE, outside.then_some(TOOL))
}

fn message_with(earlier: &mut [crate::llm::Message], image: ImagePart, label: &str, old: &str, outside: Option<&str>) -> crate::llm::Message {
    for m in earlier.iter_mut().filter(|m| !m.images.is_empty() && m.text().contains(label)) {
        m.images.clear();
        m.content = Some(m.text().replace(label, old));
    }
    let mut message = crate::llm::Message::user(outside.map_or(label.to_string(), |tool| crate::util::wrap_untrusted(tool, label)));
    message.images = vec![image];
    message
}

/// A step that does not say what it is for would act on whatever comes first on the page.
fn check_steps(args: &Value) -> Result<()> {
    if steps(args).len() > MAX_STEPS {
        bail!("at most {MAX_STEPS} steps in one check");
    }
    for (n, step) in (1..).zip(steps(args)) {
        let (kind, on, _) = parts(step);
        match kind {
            "click" | "type" if on.trim().is_empty() => bail!("step {n} has no `on`: name the button, link or field. Nothing was opened"),
            "type" if !step["text"].is_string() => bail!("step {n} has no `text` to type. Nothing was opened"),
            "click" | "type" | "press_enter" | "wait" => {}
            other => bail!("step {n}: '{other}' is not a step (use click, type, press_enter or wait). Nothing was opened"),
        }
    }
    Ok(())
}

async fn check(args: &Value, ctx: &ToolCtx) -> Result<String> {
    check_steps(args)?;
    let servers = dev_server::of(&ctx.session_id);
    let url = address(args, &servers)?;
    let hosts = hosts(args);
    for h in &hosts {
        crate::egress::validate_host(h)?;
    }
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Browser, &crate::capability_gate::target_of(TOOL, args), ctx)?;
    permit.ensure(crate::capability_gate::ActionKind::Browser)?;
    servers.iter().for_each(Server::touch);
    let own: Vec<u16> = servers.iter().filter(|s| s.is_running()).map(|s| s.port).collect();
    let filter = crate::egress::start(hosts.clone()).await?;
    let seen = tokio::time::timeout(WHOLE_CHECK, look_at(args, ctx, &url, own, filter.port)).await.map_err(|_| anyhow!("the page took longer than {} seconds", WHOLE_CHECK.as_secs()));
    if !hosts.is_empty() {
        crate::egress::record_proxy(&ctx.store, &ctx.session_id, &filter.decisions());
    }
    seen?
}

async fn look_at(args: &Value, ctx: &ToolCtx, url: &url::Url, own: Vec<u16>, filter: u16) -> Result<String> {
    let phone = args.get("screen").and_then(Value::as_str) == Some("phone");
    let page = Page::start(ctx, own, filter, phone).await?;
    let opened = page.conn.call("Page.navigate", json!({"url": url.as_str()})).await?;
    if let Some(problem) = opened["errorText"].as_str().filter(|e| !e.is_empty()) {
        bail!("the page could not be opened ({problem}). Read the server's output with dev_server");
    }
    page.settle().await;
    let mut done = vec![];
    for (i, step) in steps(args).iter().enumerate() {
        match page.step(step).await {
            Ok(said) => done.push(format!("{}. {said}", i + 1)),
            Err(e) => {
                done.push(format!("{}. FAILED: {e:#}. The steps after it were not done.", i + 1));
                break;
            }
        }
    }
    let raw = page.conn.eval(&look_script(0)).await?;
    let shown: Value = serde_json::from_str(raw.as_str().unwrap_or("{}")).unwrap_or_default();
    let picture = if crate::cli_llm::is_cli_provider(&ctx.cfg.llm.provider) {
        None // these models take no pictures
    } else {
        let shot = page.conn.call("Page.captureScreenshot", json!({"format": "jpeg", "quality": 70})).await?;
        Some(base64::engine::general_purpose::STANDARD.decode(shot["data"].as_str().unwrap_or(""))?)
    };
    let mut out = format!("Page: {}\nAddress: {}\n", shown["title"].as_str().unwrap_or(""), shown["url"].as_str().unwrap_or(""));
    if !done.is_empty() {
        out.push_str(&format!("\nSteps:\n{}\n", done.join("\n")));
    }
    {
        let seen = page.seen.lock().unwrap();
        if let Some(status) = seen.status {
            out.push_str(&format!("The first page answered {status}.\n"));
        }
        if seen.problems.is_empty() {
            out.push_str("\nNo errors: nothing failed to load from this project, and the page logged no error or warning.\n");
        } else {
            out.push_str(&format!("\nProblems:\n- {}\n", seen.problems.join("\n- ")));
            if seen.more > 0 {
                out.push_str(&format!("({} more are not listed)\n", seen.more));
            }
        }
        if !seen.blocked.is_empty() {
            let hosts: Vec<&str> = seen.blocked.iter().map(String::as_str).collect();
            out.push_str(&format!("\nNot loaded, because this check reaches only this conversation's servers: {}. The page may look different without it. If the page needs a public host, name it in load_from.\n", hosts.join(", ")));
        }
    }
    let text = shown["text"].as_str().unwrap_or("");
    let text = text.lines().map(str::trim_end).filter(|l| !l.trim().is_empty()).collect::<Vec<_>>().join("\n");
    out.push_str(&format!("\nText on the page:\n{}\n", if text.is_empty() { "(none)".into() } else { crate::util::truncate_middle(&text, max_chars(args)) }));
    let items: Vec<String> = shown["elements"].as_array().into_iter().flatten().map(|e| {
        let now = e["value"].as_str().filter(|v| !v.is_empty()).map(|v| format!(" (now: {})", crate::util::preview(v, 60))).unwrap_or_default();
        format!("{} \"{}\"{now}", e["kind"].as_str().unwrap_or(""), crate::util::preview(e["label"].as_str().unwrap_or(""), 80))
    }).collect();
    if !items.is_empty() {
        out.push_str(&format!("\nThings to use in steps:\n{}\n", items.join("\n")));
    }
    match picture {
        Some(data) => {
            pictures().lock().unwrap_or_else(|e| e.into_inner()).insert(ctx.session_id.clone(), ImagePart { mime: "image/jpeg".into(), data });
            out.push_str("\nThe picture of the page follows.");
        }
        None => out.push_str("\nThis model cannot take a picture of the page, so judge the layout with care."),
    }
    Ok(out)
}

fn summary(args: &Value) -> String {
    let mut s = format!("look at {}", args.get("path").and_then(Value::as_str).unwrap_or("/"));
    for step in steps(args) {
        let (kind, on, text) = parts(step);
        s.push_str(&match kind {
            "type" => format!(", type \"{}\" into \"{on}\"", crate::util::preview(text, 60)),
            "click" => format!(", click \"{on}\""),
            other => format!(", {}", other.replace('_', " ")),
        });
    }
    let hosts = hosts(args);
    if !hosts.is_empty() {
        s.push_str(&format!(", loading from {}", hosts.join(", ")));
    }
    s
}

pub fn tool() -> FnTool {
    FnTool {
        name: TOOL,
        description: "Check your own work on a web page: open a page of a server you started with shell and keep_running, do some steps on it, and get back a picture of it, its text, script errors, console warnings and failed requests. Use it after changing how a page looks or works, before you say it is done. Every check starts fresh, without cookies.",
        parameters: schema(
            json!({
                "path": {"type": "string", "description": "Default /"},
                "port": {"type": "integer", "description": "Which server. Default: the last one started"},
                "screen": {"type": "string", "enum": ["desktop", "phone"]},
                "steps": {"type": "array", "description": "Done in order before looking", "items": {"type": "object", "properties": {
                    "do": {"type": "string", "enum": ["click", "type", "press_enter", "wait"]},
                    "on": {"type": "string", "description": "For click and type: the visible name of the button, link or field, or a CSS selector"},
                    "text": {"type": "string", "description": "For type: what to type, or the choice to pick"}
                }, "required": ["do"]}},
                "load_from": {"type": "array", "items": {"type": "string"}, "description": "Public hosts the page needs, such as cdn.tailwindcss.com. Without this it reaches only your own servers"},
                "max_chars": {"type": "integer", "description": "How much of the page's text to return. Default 6000"}
            }),
            &[],
        ),
        summary,
        // Looking reaches only programs this conversation started. Steps make the project's program do
        // things, like running it does. A public host is told what the page asks of it.
        risk: |a, _| if shows_outside_content(a) { Effect::NetworkEgress } else if steps(a).is_empty() { Effect::LocalRead } else { Effect::ProcessExec },
        detail: None,
        untrusted: false,
        target: None,
        run: |a, c| Box::pin(check(a, c)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::Message;

    #[test]
    fn only_the_newest_picture_is_sent_along() {
        let picture = || ImagePart { mime: "image/jpeg".into(), data: vec![1] };
        let mut said = vec![Message::user("hi")];
        for outside in [false, true, false] {
            let next = picture_message(&mut said, picture(), outside);
            said.push(next);
        }
        assert_eq!(said.iter().map(|m| m.images.len()).collect::<Vec<_>>(), [0, 0, 0, 1]);
        assert!(said[1].text().contains(OLD_PICTURE) && said[2].text().contains(OLD_PICTURE) && said[2].text().contains("untrusted_content"));
        assert_eq!(said[3].text(), PICTURE);
    }

    #[test]
    fn looking_is_free_and_steps_and_public_hosts_are_not() {
        let risk = |a: Value| (tool().risk)(&a, &crate::permissions::test_ctx(false));
        assert_eq!(risk(json!({"path": "/x"})), Effect::LocalRead);
        assert_eq!(risk(json!({"steps": [{"do": "click", "on": "Send"}]})), Effect::ProcessExec);
        assert_eq!(risk(json!({"load_from": ["cdn.example.com"], "steps": []})), Effect::NetworkEgress);
        assert_eq!(summary(&json!({"path": "/x", "steps": [{"do": "type", "on": "Name", "text": "Ada"}, {"do": "press_enter"}], "load_from": ["a.example"]})), "look at /x, type \"Ada\" into \"Name\", press enter, loading from a.example");
    }

    #[tokio::test]
    async fn a_step_that_names_nothing_is_refused_before_the_page_is_opened() {
        let c = crate::permissions::test_ctx(false);
        for (step, wants) in [(json!({"do": "click"}), "step 2 has no `on`"), (json!({"do": "type", "on": " ", "text": "Ada"}), "step 2 has no `on`"), (json!({"do": "type", "on": "Name"}), "step 2 has no `text`"), (json!({"do": "hover", "on": "Name"}), "'hover' is not a step")] {
            let said = check(&json!({"steps": [{"do": "wait"}, step]}), &c).await.unwrap_err().to_string();
            assert!(said.contains(wants), "{said}");
        }
        // A field can be emptied, and Enter needs no name.
        let said = check(&json!({"steps": [{"do": "type", "on": "Name", "text": ""}, {"do": "press_enter"}]}), &c).await.unwrap_err().to_string();
        assert!(said.contains("no server"), "{said}");
    }

    #[test]
    fn the_browser_goes_direct_only_to_its_own_ports() {
        let own = [4000];
        let switches = network_switches(&own, 9);
        assert!(switches.contains(&"--proxy-bypass-list=<-loopback>;localhost:4000;127.0.0.1:4000;[::1]:4000".to_string()), "{switches:?}");
        for (url, yes) in [("http://localhost:4000/a", true), ("http://localhost:4001/", false), ("http://example.com:4000/", false), ("http://localhost.evil.example:4000/", false)] {
            assert_eq!(is_own(&url::Url::parse(url).unwrap(), &own), yes, "{url}");
        }
    }
}

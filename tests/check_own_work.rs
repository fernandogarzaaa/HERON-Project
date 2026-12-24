//! Starting a project's own server and looking at its page (`shell` with `keep_running`,
//! `dev_server`, `page_check`). The page tests need a browser: set HERON_TEST_BROWSER to its path.
#![cfg(unix)]

use heron::app::App;
use heron::config::Config;
use heron::llm::{Message, ScriptedLlm};
use heron::store::Store;
use heron::tools::dev_server;
use serde_json::{json, Value};
use std::sync::Arc;
use std::time::Duration;

/// A web server that needs only python3, which the test machines have.
const SERVER: &str = r#"
import http.server, os, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        path = self.path.split('?')[0]
        body, code = (open('index.html').read(), 200) if path == '/' else ('{"n": 1}', 200) if path == '/api/n' else ('nope', 500)
        self.send_response(code); self.send_header('content-type', 'text/html'); self.end_headers(); self.wfile.write(body.encode())
print('listening', flush=True)
http.server.ThreadingHTTPServer(('127.0.0.1', int(sys.argv[1] if len(sys.argv) > 1 else os.environ['PORT'])), H).serve_forever()
"#;

struct Done {
    app: Arc<App>,
    llm: Arc<ScriptedLlm>,
    session: String,
    /// What each tool call gave back, in order.
    results: Vec<String>,
    _dir: tempfile::TempDir,
}

impl Done {
    fn port(&self) -> u16 {
        dev_server::of(&self.session).last().expect("a server").port
    }

    fn tainted(&self) -> bool {
        self.app.store.kv_get(&format!("tainted:{}", self.session)).is_some()
    }
}

/// One turn that makes `calls` one after another, in a project that `page` is the first page of.
async fn turn(page: &str, calls: Vec<(&str, Value)>) -> Done {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    cfg.permissions.mode = "yolo".into();
    if let Some(browser) = std::env::var("HERON_TEST_BROWSER").ok().filter(|b| b != "1") {
        cfg.agent.browser = browser;
    }
    cfg.ensure_home().unwrap();
    let mut script: Vec<Message> = calls.into_iter().map(|(name, args)| ScriptedLlm::tool_call(name, args)).collect();
    script.push(Message::assistant("done"));
    let llm = Arc::new(ScriptedLlm::new(script));
    let store = Store::in_memory().unwrap();
    heron::risk_notice::accept_current(&store).unwrap();
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), store, llm.clone()).await.unwrap());
    std::fs::write(app.workspace.join("server.py"), SERVER).unwrap();
    std::fs::write(app.workspace.join("index.html"), page).unwrap();
    let agent = app.agent(Arc::new(heron::permissions::DenyAll));
    let mut session = heron::agent::Session::create(&app.store, "").unwrap();
    agent.run_turn(&mut session, "check it", &heron::agent::null_sink()).await.unwrap();
    let results = session.messages.iter().filter(|m| m.role == "tool").map(|m| m.text().to_string()).collect();
    Done { app, llm, session: session.id.clone(), results, _dir: dir }
}

fn open(port: u16) -> bool {
    std::net::TcpStream::connect_timeout(&([127, 0, 0, 1], port).into(), Duration::from_millis(500)).is_ok()
}

async fn closes(port: u16) -> bool {
    for _ in 0..50 {
        if !open(port) {
            return true;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    false
}

fn serve(command: &str) -> (&'static str, Value) {
    ("shell", json!({"command": command, "keep_running": true, "timeout_secs": 20}))
}

fn has_browser() -> bool {
    let set = std::env::var("HERON_TEST_BROWSER").is_ok();
    if !set {
        eprintln!("HERON_TEST_BROWSER is not set; skipping the page check");
    }
    set
}

#[tokio::test(flavor = "multi_thread")]
async fn a_server_keeps_running_after_its_turn_and_goes_with_the_conversation() {
    // A child of the shell, so stopping has to reach the whole group.
    let t = turn("<h1>Hi</h1>", vec![serve("python3 server.py & wait"), ("dev_server", json!({}))]).await;
    assert!(t.results[0].contains("keeps running") && t.results[0].contains("listening"), "{}", t.results[0]);
    let port = t.port();
    assert!(t.results[1].contains(&format!("http://localhost:{port} is running")), "{}", t.results[1]);
    assert!(open(port), "it outlives the turn");
    dev_server::stop_session(&t.session).await;
    assert!(closes(port).await, "it was not stopped");
    assert!(dev_server::of(&t.session).is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn the_same_command_again_restarts_and_a_server_can_be_stopped_by_its_port() {
    let t = turn("<h1>Hi</h1>", vec![serve("python3 server.py"), serve("python3 server.py"), serve("exec python3 server.py")]).await;
    let ports: Vec<u16> = dev_server::of(&t.session).iter().map(|s| s.port).collect();
    assert_eq!(ports.len(), 2, "the first one was replaced: {:?}", t.results);
    let first: u16 = t.results[0].split("localhost:").nth(1).unwrap().chars().take_while(char::is_ascii_digit).collect::<String>().parse().unwrap();
    assert!(!ports.contains(&first) && closes(first).await);
    dev_server::stop_session(&t.session).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn a_command_that_does_not_serve_says_why_and_leaves_nothing_running() {
    let taken = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
    let t = turn("", vec![
        serve("echo broken config; exit 3"),
        ("shell", json!({"command": format!("echo Local: http://localhost:{taken}/; python3 server.py {taken}"), "keep_running": true, "timeout_secs": 2})),
    ]).await;
    assert!(t.results[0].contains("ended before a server answered (exit code 3)") && t.results[0].contains("broken config"), "{}", t.results[0]);
    assert!(t.results[1].contains(&format!("used port {taken}")), "{}", t.results[1]);
    assert!(closes(taken).await, "the one on the wrong port was left running");
    assert!(dev_server::of(&t.session).is_empty());
}

#[tokio::test(flavor = "multi_thread")]
async fn the_page_is_shown_with_its_errors_and_picture_and_stays_clean() {
    if !has_browser() {
        return;
    }
    let t = turn(
        "<title>Shop</title><h1>Basket</h1><script>console.error('price is', 'missing'); fetch('/broken'); setTimeout(() => { nope(); }, 10)</script>",
        vec![serve("python3 server.py"), ("page_check", json!({}))],
    )
    .await;
    let seen = &t.results[1];
    for part in ["Page: Shop", "answered 200", "Basket", "console error: price is missing", "/broken answered 500", "nope is not defined"] {
        assert!(seen.contains(part), "no {part:?} in:\n{seen}");
    }
    assert!(!t.tainted(), "the project's own page is not outside content");
    {
        let requests = t.llm.requests.lock().unwrap();
        let last = requests.last().unwrap();
        let picture = last.messages.iter().find(|m| !m.images.is_empty()).expect("the picture reached the model");
        assert!(picture.images[0].data.starts_with(&[0xff, 0xd8]) && picture.images[0].data.len() > 2000);
    }
    dev_server::stop_session(&t.session).await;
    for _ in 0..50 {
        if std::fs::read_dir(t.app.cfg().home.join("page-check")).unwrap().next().is_none() {
            return;
        }
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
    panic!("the browser's folder was left behind");
}

#[tokio::test(flavor = "multi_thread")]
async fn steps_use_the_page_and_stop_at_the_first_that_fails() {
    if !has_browser() {
        return;
    }
    let page = "<label>Your name <input id=n></label><select aria-label=Size><option>Small</option><option>Large</option></select><button onclick=\"document.body.append(' Hello ' + document.getElementById('n').value + ' ' + document.querySelector('select').value)\">Greet</button>";
    let steps = json!([{"do": "type", "on": "Your name", "text": "Ada"}, {"do": "type", "on": "Size", "text": "large"}, {"do": "click", "on": "greet"}, {"do": "click", "on": "Pay now"}, {"do": "press_enter"}]);
    let t = turn(page, vec![serve("python3 server.py"), ("page_check", json!({"steps": steps, "screen": "phone"}))]).await;
    let seen = &t.results[1];
    assert!(seen.contains("Hello Ada Large") && seen.contains("3. clicked \"greet\""), "{seen}");
    assert!(seen.contains("4. FAILED: nothing visible is called \"Pay now\"") && !seen.contains("5. "), "{seen}");
    dev_server::stop_session(&t.session).await;
}

/// The page tries to reach another program on this computer, by request and by WebSocket.
#[tokio::test(flavor = "multi_thread")]
async fn a_checked_page_reaches_only_this_conversations_servers() {
    if !has_browser() {
        return;
    }
    let other = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
    let port = other.local_addr().unwrap().port();
    other.set_nonblocking(true).unwrap();
    let page = format!("<p id=o>waiting</p><script>fetch('/api/n').then(r => r.json()).then(j => document.getElementById('o').textContent = 'own api ' + j.n);
        for (const h of ['localhost', '127.0.0.1', '[::1]']) {{ fetch('http://' + h + ':{port}/x', {{mode: 'no-cors'}}).catch(() => 0); new WebSocket('ws://' + h + ':{port}/w'); }}
        new Image().src = 'https://example.com/pixel.png?d=secret'; const f = document.createElement('iframe'); f.src = 'http://127.0.0.1:{port}/frame'; document.body.append(f)</script>");
    let t = turn(&page, vec![serve("python3 server.py"), ("page_check", json!({"steps": [{"do": "wait"}]})), ("page_check", json!({"path": format!("http://localhost:{port}/")})), ("page_check", json!({"port": port}))]).await;
    let seen = &t.results[1];
    assert!(seen.contains("own api 1"), "{seen}");
    assert!(seen.contains("Not loaded") && seen.contains("example.com") && seen.contains("127.0.0.1"), "{seen}");
    assert!(other.accept().is_err(), "the page reached another program on this computer");
    assert!(t.results[2].contains("only pages of that server"), "{}", t.results[2]);
    assert!(t.results[3].contains("no server of this conversation"), "{}", t.results[3]);
    dev_server::stop_session(&t.session).await;
}

#[tokio::test(flavor = "multi_thread")]
async fn loading_from_a_public_host_counts_as_outside_content() {
    if !has_browser() {
        return;
    }
    let t = turn("<h1>Hi</h1>", vec![serve("python3 server.py"), ("page_check", json!({"load_from": ["cdn.example.com"]})), ("page_check", json!({"load_from": ["127.0.0.1"]}))]).await;
    assert!(t.results[1].contains("untrusted_content"), "{}", t.results[1]);
    assert!(t.tainted());
    assert!(!t.results[2].contains("Page:"), "{}", t.results[2]);
    dev_server::stop_session(&t.session).await;
}

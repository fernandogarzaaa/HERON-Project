//! Servers that keep running after the command that started them returns, so Heron can start a
//! project and look at it (`shell` with `keep_running`, then `page_check`).
//!
//! - A server is a shell command: it has the same approval, sandbox, environment and network filter.
//! - Heron picks the port, so a server's address is known to be that server and not another program.
//! - It belongs to one conversation. It ends when it is stopped, when the conversation or its project
//!   copy is deleted, after [`IDLE`] without use, and with Heron.

use super::{opt_i64, schema, FnTool, ToolCtx};
use crate::permissions::Effect;
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};
use tokio::io::{AsyncRead, AsyncReadExt};
use tokio::sync::Notify;

/// A server nobody has looked at for this long is stopped.
const IDLE: Duration = Duration::from_secs(30 * 60);
/// The most servers one conversation keeps running: a page, its API, and one more.
const MAX_SERVERS: usize = 3;
/// The latest output kept per server.
const KEEP_OUTPUT: usize = 64 * 1024;
const START_SECS: u64 = 60;

#[derive(Clone)]
pub struct Server {
    pub port: u16,
    command: String,
    output: Arc<Mutex<Vec<u8>>>,
    used: Arc<Mutex<Instant>>,
    /// How it ended, once it has.
    ended: Arc<Mutex<Option<String>>>,
    stop: Arc<Notify>,
    stopped: Arc<Notify>,
    group: Option<u32>,
    /// What its network filter let through, where there is one.
    reached: Option<crate::egress::ProxyLog>,
    /// It runs outside the sandbox.
    outside: bool,
}

type Running = Mutex<HashMap<String, Vec<Server>>>;

fn all() -> &'static Running {
    static ALL: OnceLock<Running> = OnceLock::new();
    ALL.get_or_init(Default::default)
}

fn lock<T>(m: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    m.lock().unwrap_or_else(|e| e.into_inner())
}

/// The servers of one conversation, the ended ones included until they are replaced or removed.
pub fn of(session_id: &str) -> Vec<Server> {
    lock(all()).get(session_id).cloned().unwrap_or_default()
}

impl Server {
    /// Its output is outside text when it has fetched something, or runs outside the sandbox.
    fn note_outside_output(&self, ctx: &ToolCtx, args: &Value) {
        if self.outside || super::shell::may_print_outside_text(&self.command, self.reached.as_ref()) {
            super::shell::note_outside_output(ctx, args);
        }
    }

    pub fn is_running(&self) -> bool {
        lock(&self.ended).is_none()
    }

    /// Keep it for another [`IDLE`].
    pub fn touch(&self) {
        *lock(&self.used) = Instant::now();
    }

    fn output(&self, max: usize) -> String {
        static COLOUR: OnceLock<regex::Regex> = OnceLock::new();
        let colour = COLOUR.get_or_init(|| regex::Regex::new("\x1b\\[[0-9;?]*[A-Za-z]").unwrap());
        let text = colour.replace_all(&String::from_utf8_lossy(&lock(&self.output)), "").trim().to_string();
        let skip = text.chars().count().saturating_sub(max);
        text.chars().skip(skip).collect()
    }

    fn describe(&self) -> String {
        match &*lock(&self.ended) {
            None => format!("http://localhost:{} is running: {}", self.port, self.command),
            Some(how) => format!("http://localhost:{} has ended ({how}): {}", self.port, self.command),
        }
    }

    async fn stop(&self) {
        let stopped = self.stopped.notified();
        tokio::pin!(stopped);
        stopped.as_mut().enable();
        self.stop.notify_one();
        if self.is_running() {
            let _ = tokio::time::timeout(Duration::from_secs(5), stopped).await;
        }
    }
}

fn kill(pid: Option<u32>) {
    let Some(pid) = pid else { return };
    #[cfg(unix)]
    crate::cli_llm::kill_group(pid);
    #[cfg(windows)]
    let _ = std::process::Command::new("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).stdout(std::process::Stdio::null()).stderr(std::process::Stdio::null()).status();
}

async fn keep_output(pipe: Option<impl AsyncRead + Unpin>, output: Arc<Mutex<Vec<u8>>>) {
    let Some(mut pipe) = pipe else { return };
    let mut chunk = vec![0u8; 8 * 1024];
    while let Ok(n @ 1..) = pipe.read(&mut chunk).await {
        let mut kept = lock(&output);
        kept.extend_from_slice(&chunk[..n]);
        let over = kept.len().saturating_sub(KEEP_OUTPUT);
        kept.drain(..over);
    }
}

async fn answers(port: u16) -> bool {
    let connect = |addr: &'static str| async move { tokio::time::timeout(Duration::from_millis(500), tokio::net::TcpStream::connect((addr, port))).await.is_ok_and(|r| r.is_ok()) };
    connect("127.0.0.1").await || connect("::1").await
}

/// A port in the output that is not the one Heron asked for: the program ignored `PORT`.
fn other_port(output: &str, asked: u16) -> Option<u16> {
    static URL: OnceLock<regex::Regex> = OnceLock::new();
    let url = URL.get_or_init(|| regex::Regex::new(r"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):(\d{2,5})").unwrap());
    let found = url.captures_iter(output).filter_map(|c| c[1].parse().ok()).find(|p| *p != asked);
    found
}

/// Start `command` as a server of this conversation and wait until it answers.
pub(super) async fn start(command: &str, args: &Value, ctx: &ToolCtx, folders: &[std::path::PathBuf]) -> Result<String> {
    let timeout_secs = opt_i64(args, "timeout_secs");
    if ctx.cfg.agent.shell_target() != "host" {
        bail!("keep_running works only when commands run on this computer, not in the virtual machine");
    }
    // The same command again means a restart, so the old one goes first.
    for old in of(&ctx.session_id).iter().filter(|s| !s.is_running() || s.command == command) {
        remove(&ctx.session_id, old.port).await;
    }
    if of(&ctx.session_id).len() >= MAX_SERVERS {
        bail!("{MAX_SERVERS} servers are already running in this conversation. Stop one with dev_server first:\n{}", list(&ctx.session_id));
    }
    let port = std::net::TcpListener::bind(("127.0.0.1", 0))?.local_addr()?.port();
    let mut started = super::shell::start(command, ctx, Some(port), folders).await?;
    let group = started.child.id();
    let server = Server { port, command: command.to_string(), output: Default::default(), used: Arc::new(Mutex::new(Instant::now())), ended: Default::default(), stop: Default::default(), stopped: Default::default(), group, reached: started.proxy.as_ref().map(|p| p.log()), outside: started.outside };
    // Its closing is what ends the group (see `END_WITH_HERON`), and waiting for a child closes it.
    let alive = started.child.stdin.take();
    let readers = [tokio::spawn(keep_output(started.child.stdout.take(), server.output.clone())), tokio::spawn(keep_output(started.child.stderr.take(), server.output.clone()))];
    lock(all()).entry(ctx.session_id.clone()).or_default().push(server.clone());
    let watched = server.clone();
    let (store, sid) = (ctx.store.clone(), ctx.session_id.clone());
    tokio::spawn(async move {
        let _alive = alive;
        let how = loop {
            let left = IDLE.saturating_sub(lock(&watched.used).elapsed());
            tokio::select! {
                status = started.child.wait() => break match status.ok().and_then(|s| s.code()) {
                    Some(code) => format!("exit code {code}"),
                    None => "it was killed".into(),
                },
                _ = watched.stop.notified() => break "stopped".to_string(),
                _ = tokio::time::sleep(left) => if lock(&watched.used).elapsed() >= IDLE { break "stopped after 30 minutes without use".to_string() },
            }
        };
        kill(watched.group);
        let _ = started.child.kill().await;
        for r in readers {
            // What it printed last. A process that left the group could hold the pipe open.
            let _ = tokio::time::timeout(Duration::from_secs(1), r).await;
        }
        if let Some(proxy) = &started.proxy {
            crate::egress::record_proxy(&store, &sid, &proxy.decisions());
        }
        *lock(&watched.ended) = Some(how);
        watched.stopped.notify_waiters();
    });
    // Stopped if the call is dropped (the owner stopped the reply) before the server answered.
    let mut unfinished = StopOnDrop(Some(server.clone()));
    let wait = Duration::from_secs(timeout_secs.unwrap_or(START_SECS as i64).clamp(1, 600) as u64);
    let began = Instant::now();
    while server.is_running() && began.elapsed() < wait {
        if answers(port).await {
            unfinished.0 = None;
            server.note_outside_output(ctx, args);
            return Ok(format!(
                "The server is running at http://localhost:{port} and keeps running. Look at it with page_check. Read its output or stop it with dev_server.\n{}",
                server.output(2000)
            ));
        }
        tokio::time::sleep(Duration::from_millis(150)).await;
    }
    let ended = lock(&server.ended).clone();
    server.stop().await;
    server.note_outside_output(ctx, args);
    lock(all()).entry(ctx.session_id.clone()).or_default().retain(|s| s.port != port);
    let output = server.output(4000);
    let why = match (ended, other_port(&output, port)) {
        (Some(how), _) => format!("The command ended before a server answered ({how})."),
        (None, Some(other)) => format!("The program used port {other} and not the port in the PORT variable, so it was stopped. Pass $PORT to it, for example with --port $PORT."),
        (None, None) => format!("Nothing answered on the port in the PORT variable within {} seconds, so the command was stopped. If the program needs its port as an option, pass $PORT.", wait.as_secs()),
    };
    bail!("{why}\n{}", if output.is_empty() { "(it printed nothing)" } else { &output })
}

struct StopOnDrop(Option<Server>);

impl Drop for StopOnDrop {
    fn drop(&mut self) {
        if let Some(server) = &self.0 {
            server.stop.notify_one();
        }
    }
}

async fn remove(session_id: &str, port: u16) {
    let found = {
        let mut all = lock(all());
        let Some(list) = all.get_mut(session_id) else { return };
        let found = list.iter().position(|s| s.port == port).map(|at| list.remove(at));
        if list.is_empty() {
            all.remove(session_id);
        }
        found
    };
    if let Some(server) = found {
        server.stop().await;
    }
}

/// Stop every server of one conversation, for when it or its project copy goes.
pub async fn stop_session(session_id: &str) {
    let servers = lock(all()).remove(session_id).unwrap_or_default();
    for server in servers {
        server.stop().await;
    }
}

/// Stop every server at once, when Heron ends.
pub fn kill_all() {
    for server in lock(all()).drain().flat_map(|(_, list)| list) {
        if server.is_running() {
            kill(server.group);
        }
    }
}

fn list(session_id: &str) -> String {
    of(session_id).iter().map(Server::describe).collect::<Vec<_>>().join("\n")
}

async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let servers = of(&ctx.session_id);
    if servers.is_empty() {
        bail!("no server was started in this conversation. Start one with shell and keep_running");
    }
    let Some(port) = opt_i64(args, "port") else { return Ok(list(&ctx.session_id)) };
    let Some(server) = servers.iter().find(|s| i64::from(s.port) == port) else {
        bail!("no server of this conversation has port {port}. These do:\n{}", list(&ctx.session_id));
    };
    let stop = super::opt_bool(args, "stop");
    if stop {
        remove(&ctx.session_id, server.port).await;
    }
    server.note_outside_output(ctx, args);
    let output = server.output(ctx.cfg.agent.max_tool_output_chars.min(12_000));
    Ok(format!("{}\n{}", server.describe(), if output.is_empty() { "(it printed nothing)" } else { &output }))
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: "dev_server",
        description: "The servers this conversation started with shell and keep_running: list them, or read the latest output of one, or stop it.",
        parameters: schema(json!({"port": {"type": "integer", "description": "Which server. Left out: list them all"}, "stop": {"type": "boolean"}}), &[]),
        summary: |a| match (opt_i64(a, "port"), super::opt_bool(a, "stop")) {
            (Some(p), true) => format!("stop the server on port {p}"),
            (Some(p), false) => format!("read the output of the server on port {p}"),
            _ => "list the servers of this conversation".into(),
        },
        // It reaches only what this conversation started itself.
        risk: |_, _| Effect::LocalRead,
        detail: None,
        untrusted: false,
        target: None,
        run: |a, c| Box::pin(run(a, c)),
    }]
}

//! Signing in to a CLI provider from Heron, instead of from Terminal.
//!
//! Heron runs the provider's own, unmodified login command and passes on the two things a person
//! needs: the sign-in page's address, and, when the page shows a code, the code back to the command.
//! The CLI keeps the login where it always does. Heron never reads, stores or logs it, and shows
//! nothing else the command prints.
//!
//! The commands come only from the table here. The address is shown only when it is an https page on
//! the provider's own site. Owner routes start, poll and cancel one sign-in at a time; no tool does.

use crate::accounts::Account;
use crate::cli_llm::{spec_for, CHILD_ENV_ALLOWED};
use crate::config::Config;
use serde::Serialize;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;
use tokio::io::{AsyncReadExt, AsyncWriteExt};

/// One way to sign in to one CLI.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Method {
    pub provider: &'static str,
    pub id: &'static str,
    pub label: &'static str,
    args: &'static [&'static str],
    /// Hosts, and their subdomains, whose pages may be shown.
    hosts: &'static [&'static str],
    /// The page shows a code that the command reads back.
    pub takes_code: bool,
    /// The command prints a short code that the owner types into the page.
    shows_code: bool,
}

/// `claude auth login --help` (2.1.355) and codex-rs/cli/src/main.rs. Antigravity's is the login T3
/// Code uses; Heron has not run it against a live account.
pub const METHODS: &[Method] = &[
    Method { provider: "claude-cli", id: "subscription", label: "Claude Pro or Max", args: &["auth", "login", "--claudeai"], hosts: &["claude.ai", "claude.com", "anthropic.com"], takes_code: true, shows_code: false },
    Method { provider: "claude-cli", id: "console", label: "Anthropic Console (billed by use)", args: &["auth", "login", "--console"], hosts: &["claude.ai", "claude.com", "anthropic.com"], takes_code: true, shows_code: false },
    Method { provider: "claude-cli", id: "sso", label: "Company single sign-on", args: &["auth", "login", "--sso"], hosts: &["claude.ai", "claude.com", "anthropic.com"], takes_code: true, shows_code: false },
    Method { provider: "codex-cli", id: "chatgpt", label: "ChatGPT", args: &["login"], hosts: &["openai.com", "chatgpt.com"], takes_code: false, shows_code: false },
    Method { provider: "codex-cli", id: "device", label: "ChatGPT with a code (another device)", args: &["login", "--device-auth"], hosts: &["openai.com", "chatgpt.com"], takes_code: false, shows_code: true },
    Method { provider: "antigravity-cli", id: "google", label: "Google account", args: &["acp", "--login"], hosts: &["accounts.google.com"], takes_code: true, shows_code: false },
];

pub fn methods(provider: &str) -> Vec<&'static Method> {
    METHODS.iter().filter(|m| m.provider == provider).collect()
}

/// The providers whose sign-in Settings and the first-run guide may start.
pub const IN_SETTINGS: &[&str] = &["claude-cli", "codex-cli"];

/// What a sign-in started from Settings is filed under. No account has a colon in its id.
pub fn settings_id(provider: &str) -> String {
    format!("provider:{provider}")
}

const TIMEOUT: Duration = Duration::from_secs(600);
const MAX_OUTPUT: usize = 64 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Phase {
    Starting,
    /// The page is ready: the owner signs in there.
    Waiting,
    /// The command ended; Heron is asking the CLI whether it is signed in.
    Checking,
    Done,
    Failed,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Status {
    pub account: String,
    pub method: &'static str,
    pub phase: Phase,
    pub url: Option<String>,
    /// The code to type into the page.
    pub code: Option<String>,
    pub takes_code: bool,
    pub error: Option<String>,
}

struct Job {
    n: u64,
    status: Status,
    stdin: Option<tokio::sync::mpsc::Sender<String>>,
    stop: Option<tokio::sync::oneshot::Sender<()>>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum StartError {
    NoMethod,
    NotInstalled(String),
    Busy,
    Spawn(String),
}

/// The one sign-in job: running, or the last one that ended.
#[derive(Default)]
pub struct Logins {
    job: Arc<Mutex<Option<Job>>>,
    next: std::sync::atomic::AtomicU64,
}

fn ansi() -> &'static regex::Regex {
    static RE: OnceLock<regex::Regex> = OnceLock::new();
    RE.get_or_init(|| regex::Regex::new(r"\x1b\[[0-9;?]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)").expect("a fixed pattern"))
}

/// The first complete sign-in address in the output: https, on one of `hosts`, no login in it.
/// Complete means something follows it, so a half-read address is never shown.
fn sign_in_url(output: &str, hosts: &[&str]) -> Option<String> {
    static RE: OnceLock<regex::Regex> = OnceLock::new();
    let re = RE.get_or_init(|| regex::Regex::new(r#"(https://[^\s"'<>\\^`{|}]{4,4096})\s"#).expect("a fixed pattern"));
    re.captures_iter(output).filter_map(|c| c.get(1)).map(|m| m.as_str()).find(|raw| {
        url::Url::parse(raw).is_ok_and(|u| {
            let host = u.host_str().unwrap_or("").to_ascii_lowercase();
            u.username().is_empty() && u.password().is_none() && u.port().is_none() && hosts.iter().any(|h| host == *h || host.ends_with(&format!(".{h}")))
        })
    }).map(str::to_string)
}

/// Codex's one-time code, alone on its line (`ABCD-12345`).
fn device_code(output: &str) -> Option<String> {
    static RE: OnceLock<regex::Regex> = OnceLock::new();
    let re = RE.get_or_init(|| regex::Regex::new(r"(?m)^\s*([A-Z0-9]{4,5}-[A-Z0-9]{4,5})\s*$").expect("a fixed pattern"));
    // Only a finished line: the last one may still be arriving.
    let finished = &output[..output.rfind('\n')? + 1];
    re.captures(finished).map(|c| c[1].to_string())
}

/// The command to run: a program, its arguments and its whole environment.
struct Plan {
    program: PathBuf,
    args: Vec<String>,
    env: Vec<(String, String)>,
    method: &'static Method,
}

/// `on` holds the settings that `provider` runs with: its binary and its login folder.
fn plan(on: &Config, provider: &str, method_id: &str) -> Result<Plan, StartError> {
    let all = methods(provider);
    let method = all.iter().find(|m| m.id == method_id).or_else(|| all.first().filter(|_| method_id.is_empty())).copied().ok_or(StartError::NoMethod)?;
    let spec = spec_for(provider).ok_or(StartError::NoMethod)?;
    let program = crate::cli_llm::resolve_binary(spec.binary, &on.llm.cli_command).ok_or_else(|| StartError::NotInstalled(format!("{} is not installed. {}", spec.display_name, crate::install::install_text(&spec))))?;
    let mut env: Vec<(String, String)> = CHILD_ENV_ALLOWED.iter().filter_map(|k| std::env::var(k).ok().map(|v| (k.to_string(), v))).collect();
    if let Some(var) = spec.config_dir_env {
        if !on.llm.cli_config_dir.is_empty() {
            env.push((var.into(), on.llm.cli_config_dir.clone()));
        } else if let Ok(v) = std::env::var(var) {
            env.push((var.into(), v));
        }
    }
    Ok(Plan { program, args: method.args.iter().map(|a| a.to_string()).collect(), env, method })
}

impl Logins {
    /// Start signing `account` in. The command runs outside the CLI's sandbox: it has to open the
    /// browser, listen for the page's answer on this computer, and save the login.
    pub fn start(&self, cfg: Arc<Config>, account: Account, method_id: &str) -> Result<(), StartError> {
        let plan = plan(&crate::accounts::config_for(&cfg, &account, None), &account.provider, method_id)?;
        crate::accounts::ensure_login_dir(&cfg, &account).map_err(|e| StartError::Spawn(e.to_string()))?;
        self.run(plan, account.id.clone(), async move {
            verdict(crate::accounts::probe(&cfg, &account).await.and_then(|s| s.logged_in))
        })
    }

    /// Start the sign-in of a provider as it stands in Settings, where no account is needed.
    /// The caller has checked that nobody is signed in there.
    pub fn start_in_settings(&self, cfg: Arc<Config>, provider: &str) -> Result<(), StartError> {
        let spec = spec_for(provider).filter(|_| IN_SETTINGS.contains(&provider)).ok_or(StartError::NoMethod)?;
        let mut on = (*cfg).clone();
        // The binary and the login folder in Settings are those of the provider chosen there, as in `probe_status`.
        if on.llm.provider.trim() != provider {
            on.llm.cli_command = String::new();
            on.llm.cli_config_dir = String::new();
        }
        on.llm.cli_config_dir = on.llm.cli_config_dir.trim().to_string();
        self.run(plan(&on, provider, "")?, settings_id(provider), async move {
            verdict(crate::cli_llm::probe_status(&cfg, &spec).await.logged_in)
        })
    }

    fn run(&self, plan: Plan, account: String, verify: impl std::future::Future<Output = Result<(), String>> + Send + 'static) -> Result<(), StartError> {
        let mut slot = self.job.lock().unwrap();
        if slot.as_ref().is_some_and(|j| !matches!(j.status.phase, Phase::Done | Phase::Failed)) {
            return Err(StartError::Busy);
        }
        let mut cmd = tokio::process::Command::new(&plan.program);
        cmd.args(&plan.args)
            .env_clear()
            .envs(plan.env.iter().map(|(k, v)| (k, v)))
            // Never the working folder: a CLI reads project settings from where it starts.
            .current_dir(std::env::temp_dir())
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .kill_on_drop(true);
        #[cfg(unix)]
        cmd.process_group(0);
        let mut child = cmd.spawn().map_err(|e| StartError::Spawn(e.to_string()))?;
        let n = self.next.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        let (code_tx, mut code_rx) = tokio::sync::mpsc::channel::<String>(4);
        let (stop_tx, mut stop_rx) = tokio::sync::oneshot::channel::<()>();
        let method = plan.method;
        *slot = Some(Job {
            n,
            status: Status { account, method: method.id, phase: Phase::Starting, url: None, code: None, takes_code: method.takes_code, error: None },
            stdin: Some(code_tx),
            stop: Some(stop_tx),
        });
        drop(slot);

        let job = self.job.clone();
        let set = move |f: &mut dyn FnMut(&mut Job)| {
            if let Some(j) = job.lock().unwrap().as_mut().filter(|j| j.n == n) {
                f(j);
            }
        };
        let (mut stdin, stdout, stderr) = (child.stdin.take(), child.stdout.take(), child.stderr.take());
        tokio::spawn(async move {
            let pid = child.id();
            let output = Arc::new(Mutex::new(String::new()));
            let (seen_tx, mut seen_rx) = tokio::sync::mpsc::channel::<()>(1);
            // Codex prints its sign-in page on stderr.
            tokio::spawn(read(stdout, output.clone(), seen_tx.clone()));
            tokio::spawn(read(stderr, output.clone(), seen_tx));
            let deadline = tokio::time::sleep(TIMEOUT);
            tokio::pin!(deadline);
            let ended = loop {
                tokio::select! {
                    status = child.wait() => break match status {
                        Ok(s) if s.success() => Ok(()),
                        Ok(_) => Err(failure(&output.lock().unwrap())),
                        Err(e) => Err(format!("The sign-in could not be followed: {e}")),
                    },
                    _ = &mut deadline => break Err("Nobody finished the sign-in within ten minutes. Start it again.".into()),
                    _ = &mut stop_rx => break Err("Cancelled.".into()),
                    Some(code) = code_rx.recv() => {
                        if let Some(pipe) = stdin.as_mut() {
                            let _ = pipe.write_all(format!("{code}\n").as_bytes()).await;
                            let _ = pipe.flush().await;
                        }
                    }
                    Some(()) = seen_rx.recv() => {
                        let text = ansi().replace_all(&output.lock().unwrap(), "").into_owned();
                        let url = sign_in_url(&text, method.hosts);
                        let code = if method.shows_code { device_code(&text) } else { None };
                        set(&mut |j| {
                            if j.status.phase == Phase::Starting && url.is_some() && (code.is_some() || !method.shows_code) {
                                j.status.phase = Phase::Waiting;
                                j.status.url = url.clone();
                                j.status.code = code.clone();
                            }
                        });
                    }
                }
            };
            // Whatever the command started goes with it.
            if let Some(pid) = pid {
                crate::cli_llm::kill_group(pid);
            }
            let _ = child.start_kill();
            set(&mut |j| {
                j.stdin = None;
                j.status.url = None;
                j.status.code = None;
                j.status.phase = Phase::Checking;
            });
            let ended = match ended {
                Ok(()) => verify.await,
                Err(e) => Err(e),
            };
            set(&mut |j| {
                j.stop = None;
                match &ended {
                    Ok(()) => j.status.phase = Phase::Done,
                    Err(e) => {
                        j.status.phase = Phase::Failed;
                        j.status.error = Some(e.clone());
                    }
                }
            });
        });
        Ok(())
    }

    pub fn status(&self, account: &str) -> Option<Status> {
        self.job.lock().unwrap().as_ref().filter(|j| j.status.account == account).map(|j| j.status.clone())
    }

    /// Hand the code from the page to the waiting command. It is not kept.
    pub fn submit(&self, account: &str, code: &str) -> Result<(), &'static str> {
        let code = code.trim();
        if code.is_empty() || code.len() > 4096 || code.chars().any(|c| c.is_whitespace() || c.is_control()) {
            return Err("Paste the whole code from the page, with no spaces in it.");
        }
        let guard = self.job.lock().unwrap();
        let job = guard.as_ref().filter(|j| j.status.account == account && j.status.phase == Phase::Waiting && j.status.takes_code).ok_or("No sign-in is waiting for a code.")?;
        job.stdin.as_ref().ok_or("No sign-in is waiting for a code.")?.try_send(code.into()).map_err(|_| "The sign-in is not taking codes right now.")
    }

    /// Stop the running sign-in for this account. False when none is running.
    pub fn cancel(&self, account: &str) -> bool {
        let mut guard = self.job.lock().unwrap();
        guard.as_mut().filter(|j| j.status.account == account).and_then(|j| j.stop.take()).is_some_and(|stop| stop.send(()).is_ok())
    }
}

/// The command ended well, but the CLI has the last word on whether it is signed in.
fn verdict(logged_in: Option<bool>) -> Result<(), String> {
    match logged_in {
        Some(false) => Err("The sign-in ended, but the CLI still says it is signed out. Try again.".into()),
        _ => Ok(()),
    }
}

/// Why the command failed, in Heron's words. What it printed may hold a code or an address, so it
/// is not repeated.
fn failure(output: &str) -> String {
    let lower = output.to_lowercase();
    if lower.contains("device code login is not enabled") || lower.contains("device code request failed") {
        "ChatGPT refused the code sign-in. Turn on device code sign-in for Codex in ChatGPT's security settings, or sign in with the browser.".into()
    } else if lower.contains("address already in use") || lower.contains("port") && lower.contains("in use") {
        "Another sign-in is already open on this computer. Close it, then try again.".into()
    } else {
        "The sign-in did not finish. Try again.".into()
    }
}

async fn read<R: tokio::io::AsyncRead + Unpin>(stream: Option<R>, output: Arc<Mutex<String>>, seen: tokio::sync::mpsc::Sender<()>) {
    let Some(mut stream) = stream else { return };
    let mut buf = [0u8; 4096];
    while let Ok(n) = stream.read(&mut buf).await {
        if n == 0 {
            return;
        }
        {
            let mut out = output.lock().unwrap();
            // The pipe is still drained past the cap, so the command never blocks on it.
            if out.len() < MAX_OUTPUT {
                out.push_str(&String::from_utf8_lossy(&buf[..n]));
            }
        }
        let _ = seen.try_send(());
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_providers_own_https_page_is_shown() {
        let hosts = &["claude.ai", "claude.com"];
        let url = "https://claude.com/cai/oauth/authorize?code=true&state=x";
        assert_eq!(sign_in_url(&format!("visit: {url}\n\nPaste code"), hosts).as_deref(), Some(url));
        for bad in ["https://claude.com.evil.example/x ", "http://claude.com/x ", "https://evil.example/claude.com ", "https://claude.com@evil.example/ ", "https://claude.com:444/x ", "https://claude.com/still-arriving"] {
            assert_eq!(sign_in_url(bad, hosts), None, "{bad}");
        }
    }

    #[test]
    fn the_codex_code_is_read_through_its_colours() {
        let printed = "\nWelcome to Codex [v\x1b[90m0.179.0\x1b[0m]\n1. Open this link\n   \x1b[94mhttps://auth.openai.com/codex/device\x1b[0m\n2. Enter\n   \x1b[94mABCD-12345\x1b[0m\n";
        let text = ansi().replace_all(printed, "");
        assert_eq!(sign_in_url(&text, &["openai.com"]).as_deref(), Some("https://auth.openai.com/codex/device"));
        assert_eq!(device_code(&text).as_deref(), Some("ABCD-12345"));
        assert_eq!(device_code("ABCD-12"), None);
    }

    #[test]
    fn every_method_is_a_login_of_a_known_provider() {
        for m in METHODS {
            let spec = spec_for(m.provider).unwrap();
            assert!(!spec.binary.is_empty() && !m.hosts.is_empty());
            assert!(m.args.iter().any(|a| a.contains("login")), "{m:?}");
        }
    }

    #[cfg(unix)]
    mod run {
        use super::*;

        fn script(body: &str, method: &'static Method) -> Plan {
            Plan { program: "/bin/sh".into(), args: vec!["-c".into(), body.into()], env: vec![("PATH".into(), "/usr/bin:/bin".into())], method }
        }

        async fn until(logins: &Logins, phase: Phase) -> Status {
            for _ in 0..200 {
                let s = logins.status("a").unwrap();
                if s.phase == phase {
                    return s;
                }
                tokio::time::sleep(Duration::from_millis(25)).await;
            }
            panic!("never reached {phase:?}: {:?}", logins.status("a"));
        }

        #[tokio::test]
        async fn the_pasted_code_reaches_the_command_and_nothing_is_kept() {
            let dir = tempfile::tempdir().unwrap();
            let got = dir.path().join("got");
            let body = format!("echo 'visit: https://claude.ai/oauth?x=1'; printf 'Paste code: '; read c; printf %s \"$c\" > {}", got.display());
            let logins = Logins::default();
            logins.run(script(&body, &METHODS[0]), "a".into(), async { Ok(()) }).unwrap();
            let waiting = until(&logins, Phase::Waiting).await;
            assert_eq!(waiting.url.as_deref(), Some("https://claude.ai/oauth?x=1"));
            assert_eq!(logins.run(script("true", &METHODS[0]), "b".into(), async { Ok(()) }), Err(StartError::Busy));
            assert!(logins.submit("a", "two words").is_err());
            assert!(logins.submit("b", "abc").is_err(), "a code goes only to its own account's sign-in");
            logins.submit("a", " abc#123 ").unwrap();
            let done = until(&logins, Phase::Done).await;
            assert_eq!(std::fs::read_to_string(&got).unwrap(), "abc#123");
            assert_eq!((done.url, done.code), (None, None));
        }

        #[tokio::test]
        async fn a_failed_or_cancelled_sign_in_says_so_without_the_output() {
            let logins = Logins::default();
            logins.run(script("echo secret-token-123 >&2; exit 1", &METHODS[0]), "a".into(), async { Ok(()) }).unwrap();
            let failed = until(&logins, Phase::Failed).await;
            assert!(!failed.error.unwrap().contains("secret"));
            logins.run(script("sleep 60", &METHODS[0]), "a".into(), async { Ok(()) }).unwrap();
            assert!(logins.cancel("a"));
            assert_eq!(until(&logins, Phase::Failed).await.error.as_deref(), Some("Cancelled."));
            assert!(!logins.cancel("a"));
            logins.run(script("true", &METHODS[3]), "a".into(), async { Err("still signed out".into()) }).unwrap();
            assert_eq!(until(&logins, Phase::Failed).await.error.as_deref(), Some("still signed out"));
        }
    }
}

//! Installing a missing CLI provider from Settings (F05).
//!
//! The command comes only from the provider table in `cli_llm.rs`: no request body, model, tool or
//! config value supplies a package name. The owner routes in `server.rs` start, poll and cancel one
//! job at a time. The runner never uses a shell and gives the child an allowlisted environment.

use crate::cli_llm::{CliSpec, CHILD_ENV_ALLOWED};
use serde_json::{json, Value};
use std::collections::VecDeque;
use tokio::io::AsyncReadExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, RwLock};
use std::time::{Duration, Instant};

/// How a provider's binary is installed. Packages and versions are copied from the vendor's own
/// page by hand (f05v-install-methods.txt); an unverified row is `Page` or `NoInstaller`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InstallMethod {
    Npm { package: &'static str, version: &'static str },
    Brew { formula: &'static str },
    /// Nothing Heron may run (a piped shell script, or a method it could not verify): open the page.
    Page { url: &'static str },
    /// No Install button: the custom CLI, and providers with no official source found.
    NoInstaller,
}

/// Names the install child may inherit besides [`CHILD_ENV_ALLOWED`]: where npm and Homebrew keep
/// their prefix, cache and registry. Nothing else, so no token reaches a package's install script.
pub const INSTALL_ENV_EXTRA: &[&str] = &[
    "npm_config_prefix",
    "npm_config_cache",
    "npm_config_registry",
    "NPM_CONFIG_PREFIX",
    "NPM_CONFIG_CACHE",
    "NPM_CONFIG_REGISTRY",
    "HOMEBREW_PREFIX",
    "HOMEBREW_CELLAR",
    "HOMEBREW_REPOSITORY",
    "HOMEBREW_CACHE",
];

const KEEP_LINES: usize = 500;
const MAX_LINE: usize = 64 * 1024;
const KEEP_FINISHED: Duration = Duration::from_secs(600);

/// These pinned packages replace a placeholder binary in `postinstall` (checked on the registry
/// 2026-12-18): `@anthropic-ai/claude-code@2.1.352` (`install.cjs`) and `@opencode/cli@2.6.3`
/// (`postinstall.mjs`). Without that script the command npm puts on `PATH` is not the real CLI.
/// The other npm rows ship a JavaScript launcher and have no `install` or `postinstall` script, or
/// (cline) only cache a binary that launcher already finds, so they install with `--ignore-scripts`.
pub fn npm_requires_lifecycle_scripts(package: &str) -> bool {
    matches!(package, "@anthropic-ai/claude-code" | "@opencode/cli")
}

/// Whether this install runs the package's lifecycle scripts.
pub fn install_runs_scripts(method: &InstallMethod) -> bool {
    match method {
        InstallMethod::Npm { package, .. } => npm_requires_lifecycle_scripts(package),
        InstallMethod::Brew { .. } | InstallMethod::Page { .. } | InstallMethod::NoInstaller => false,
    }
}

/// `["npm", "install", "-g", "--ignore-scripts", "pkg@version"]`, or without `--ignore-scripts`
/// when the package cannot install a working command otherwise. `["brew", "install", formula]`.
/// None for a page.
pub fn install_command(method: &InstallMethod) -> Option<Vec<String>> {
    match method {
        InstallMethod::Npm { package, version } => {
            let mut cmd = vec!["npm".into(), "install".into(), "-g".into()];
            if !npm_requires_lifecycle_scripts(package) {
                cmd.push("--ignore-scripts".into());
            }
            cmd.push(format!("{package}@{version}"));
            Some(cmd)
        }
        InstallMethod::Brew { formula } => Some(vec!["brew".into(), "install".into(), (*formula).into()]),
        InstallMethod::Page { .. } | InstallMethod::NoInstaller => None,
    }
}

/// The command for a provider id, from the table only.
pub fn install_command_for(id: &str) -> Option<Vec<String>> {
    crate::cli_llm::spec_for(id).and_then(|s| install_command(&s.install))
}

/// What status and error text says about installing: replaces the old free-text hint.
pub fn install_text(spec: &CliSpec) -> String {
    match (&spec.install, install_command(&spec.install)) {
        (_, Some(cmd)) => format!("Install it with `{}`.", cmd.join(" ")),
        (InstallMethod::Page { url }, None) => format!("Install it from {url}."),
        _ if spec.id == "custom-cli" => "Set [llm] cli_command to the binary.".to_string(),
        _ => format!("No official installer is known for {}. Install it yourself so `{}` is on your PATH.", spec.display_name, spec.binary),
    }
}

const FOLDER_YOU_OWN: &str = if cfg!(windows) {
    "run `npm config set prefix %USERPROFILE%\\npm-global` and add that folder to your PATH"
} else {
    "run `npm config set prefix ~/.npm-global` and add ~/.npm-global/bin to your PATH"
};
const NOT_ON_PATH: &str = if cfg!(target_os = "macos") {
    "is not on this Mac's PATH yet. Add the install folder to PATH, or open a new Terminal, then check again."
} else {
    "is not on this computer's PATH yet. Add the install folder to PATH, restart Heron, then check again."
};

/// The environment for the install child: the allowed names that `get` finds, with `PATH` rewritten
/// so the folder of the resolved `npm` or `brew` comes first.
pub fn install_env(get: &dyn Fn(&str) -> Option<String>, program_dir: &Path) -> Vec<(String, String)> {
    let mut env = Vec::new();
    for name in CHILD_ENV_ALLOWED.iter().chain(INSTALL_ENV_EXTRA) {
        let value = get(name);
        if *name == "PATH" {
            let rest = value.unwrap_or_else(|| if cfg!(windows) { String::new() } else { "/usr/bin:/bin:/usr/sbin:/sbin".to_string() });
            let joined = std::env::join_paths(std::iter::once(program_dir.to_path_buf()).chain(std::env::split_paths(&rest).filter(|p| !p.as_os_str().is_empty())));
            // A folder with the separator in its name cannot be in a PATH.
            env.push((name.to_string(), joined.map(|p| p.to_string_lossy().into_owned()).unwrap_or(rest)));
        } else if let Some(v) = value {
            env.push((name.to_string(), v));
        }
    }
    env
}

/// A readable reason for a failed install, when the output shows one we know.
pub fn map_error(lines: &[String], exit_code: Option<i32>) -> Option<String> {
    if exit_code == Some(0) {
        return None;
    }
    let has = |needle: &str| lines.iter().any(|l| l.contains(needle));
    if has("EACCES") || has("EPERM") {
        return Some(format!("npm has no permission to write to its global folder. Give npm a folder you own ({FOLDER_YOU_OWN}), or fix the folder's permission, then try again."));
    }
    if has("ENOTFOUND") || has("ETIMEDOUT") || has("ECONNRESET") || has("EAI_AGAIN") {
        return Some("The install could not reach the package registry. Check the network or proxy, then try again.".to_string());
    }
    None
}

/// The seams a test replaces: finding `npm` and `brew`, starting the child, and looking for the
/// installed binary.
pub trait InstallRunner: Send + Sync {
    fn resolve(&self, tool: &str) -> Option<PathBuf>;
    fn spawn(&self, program: &Path, args: &[String], env: &[(String, String)]) -> std::io::Result<tokio::process::Child>;
    fn detect(&self, binary: &str) -> Option<PathBuf>;
    fn parent_env(&self, key: &str) -> Option<String>;
}

pub struct RealRunner;

impl InstallRunner for RealRunner {
    fn resolve(&self, tool: &str) -> Option<PathBuf> {
        crate::cli_llm::resolve_binary(tool, "")
    }
    fn spawn(&self, program: &Path, args: &[String], env: &[(String, String)]) -> std::io::Result<tokio::process::Child> {
        let mut cmd = tokio::process::Command::new(program);
        cmd.args(args)
            .env_clear()
            .envs(env.iter().map(|(k, v)| (k, v)))
            .stdin(std::process::Stdio::null())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped())
            .kill_on_drop(false);
        #[cfg(unix)]
        cmd.process_group(0);
        #[cfg(windows)]
        cmd.creation_flags(windows_flags::CREATE_NEW_PROCESS_GROUP | windows_flags::CREATE_NO_WINDOW);
        cmd.spawn()
    }
    fn detect(&self, binary: &str) -> Option<PathBuf> {
        crate::cli_llm::resolve_binary(binary, "")
    }
    fn parent_env(&self, key: &str) -> Option<String> {
        std::env::var(key).ok()
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum StartError {
    /// The method has no command to run.
    PageOnly(Option<&'static str>),
    Busy,
    /// `npm` or `brew` does not resolve.
    Needs { need: &'static str, url: &'static str },
    Spawn(String),
}

struct JobState {
    id: u64,
    provider: String,
    first: usize,
    lines: VecDeque<String>,
    done: bool,
    exit_code: Option<i32>,
    error: Option<String>,
    installed: Option<bool>,
    pgid: Option<u32>,
    cancelled: bool,
    finished_at: Option<Instant>,
}

/// The one install job: running, or finished and kept for ten minutes.
pub struct Installs {
    runner: RwLock<Arc<dyn InstallRunner>>,
    job: Arc<Mutex<Option<JobState>>>,
    next_id: std::sync::atomic::AtomicU64,
    grace: Mutex<Duration>,
}

impl Installs {
    pub fn new(runner: Arc<dyn InstallRunner>) -> Self {
        Installs { runner: RwLock::new(runner), job: Default::default(), next_id: 1.into(), grace: Mutex::new(Duration::from_secs(3)) }
    }

    pub fn real() -> Self {
        Self::new(Arc::new(RealRunner))
    }

    /// Tests: how long Cancel waits after SIGTERM before SIGKILL.
    pub fn set_grace(&self, grace: Duration) {
        *self.grace.lock().unwrap() = grace;
    }

    pub fn start(&self, spec: &CliSpec) -> Result<u64, StartError> {
        let page = match spec.install {
            InstallMethod::Page { url } => Some(url),
            _ => None,
        };
        let Some(argv) = install_command(&spec.install) else { return Err(StartError::PageOnly(page)) };
        let runner = self.runner.read().unwrap().clone();
        let (need, url) = if argv[0] == "npm" { ("node", "https://nodejs.org/en/download") } else { ("brew", "https://brew.sh") };
        let Some(program) = runner.resolve(&argv[0]) else { return Err(StartError::Needs { need, url }) };
        let dir = program.parent().map(Path::to_path_buf).unwrap_or_default();
        let env = install_env(&|k| runner.parent_env(k), &dir);

        let mut slot = self.job.lock().unwrap();
        if slot.as_ref().is_some_and(|j| !j.done) {
            return Err(StartError::Busy);
        }
        let mut child = runner.spawn(&program, &argv[1..], &env).map_err(|e| StartError::Spawn(e.to_string()))?;
        let id = self.next_id.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        *slot = Some(JobState {
            id,
            provider: spec.id.to_string(),
            first: 0,
            lines: VecDeque::new(),
            done: false,
            exit_code: None,
            error: None,
            installed: None,
            pgid: child.id(),
            cancelled: false,
            finished_at: None,
        });
        drop(slot);

        let stdout = child.stdout.take();
        let stderr = child.stderr.take();
        let job = self.job.clone();
        let binary = spec.binary;
        let name = spec.display_name;
        tokio::spawn(async move {
            let out = tokio::spawn(pump(stdout, job.clone(), id));
            let err = tokio::spawn(pump(stderr, job.clone(), id));
            let status = child.wait().await;
            let _ = out.await;
            let _ = err.await;
            let code = status.as_ref().ok().and_then(|s| s.code());
            let installed = (code == Some(0)).then(|| runner.detect(binary).is_some());
            let mut guard = job.lock().unwrap();
            let Some(j) = guard.as_mut().filter(|j| j.id == id) else { return };
            j.exit_code = code;
            j.installed = installed;
            j.error = if j.cancelled {
                Some("Cancelled.".to_string())
            } else if let Err(e) = &status {
                Some(format!("The install could not be waited on: {e}"))
            } else if code != Some(0) {
                let lines: Vec<String> = j.lines.iter().cloned().collect();
                Some(map_error(&lines, code).unwrap_or_else(|| match code {
                    Some(c) => format!("The install stopped with exit code {c}."),
                    None => "The install was stopped by a signal.".to_string(),
                }))
            } else if installed == Some(false) {
                Some(format!("The install finished, but `{binary}` {NOT_ON_PATH} ({name})"))
            } else {
                None
            };
            j.done = true;
            j.pgid = None;
            j.finished_at = Some(Instant::now());
        });
        Ok(id)
    }

    /// The job for this provider, from line `from`. None when there is none (or it expired).
    pub fn status(&self, id: &str, from: usize) -> Option<Value> {
        let guard = self.job.lock().unwrap();
        let j = guard.as_ref().filter(|j| j.provider == id)?;
        if j.finished_at.is_some_and(|t| t.elapsed() > KEEP_FINISHED) {
            return None;
        }
        let dropped = from < j.first;
        let skip = from.saturating_sub(j.first);
        let lines: Vec<&String> = j.lines.iter().skip(skip).collect();
        Some(json!({
            "job": j.id, "lines": lines, "next": j.first + j.lines.len(), "dropped": dropped,
            "done": j.done, "exit_code": j.exit_code, "error": j.error, "installed": j.installed,
        }))
    }

    /// Stop the running job for this provider. False when none is running.
    pub fn cancel(&self, id: &str) -> bool {
        let (job_id, pgid) = {
            let mut guard = self.job.lock().unwrap();
            let Some(j) = guard.as_mut().filter(|j| j.provider == id && !j.done) else { return false };
            j.cancelled = true;
            (j.id, j.pgid)
        };
        let Some(pgid) = pgid else { return true };
        #[cfg(unix)]
        unsafe {
            libc::killpg(pgid as libc::pid_t, libc::SIGTERM);
        }
        #[cfg(windows)]
        terminate_tree(pgid);
        #[cfg(not(windows))]
        {
            let job = self.job.clone();
            let grace = *self.grace.lock().unwrap();
            tokio::spawn(async move {
                tokio::time::sleep(grace).await;
                let still_running = job.lock().unwrap().as_ref().is_some_and(|j| j.id == job_id && !j.done);
                if still_running {
                    crate::cli_llm::kill_group(pgid);
                }
            });
        }
        #[cfg(windows)]
        let _ = job_id;
        true
    }
}

#[cfg(windows)]
mod windows_flags {
    pub const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
    pub const CREATE_NO_WINDOW: u32 = 0x0800_0000;
}

/// Windows has no process groups to signal and no SIGTERM, so Cancel ends the install and everything
/// it started (`npm.cmd` runs `node`) with `taskkill /T /F` on the child's id.
#[cfg(windows)]
fn terminate_tree(pid: u32) {
    use std::os::windows::process::CommandExt;
    let _ = std::process::Command::new("taskkill")
        .args(["/PID", &pid.to_string(), "/T", "/F"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .creation_flags(windows_flags::CREATE_NO_WINDOW)
        .spawn();
}

async fn pump<R: tokio::io::AsyncRead + Unpin>(stream: Option<R>, job: Arc<Mutex<Option<JobState>>>, id: u64) {
    use tokio::io::AsyncBufReadExt;
    let Some(stream) = stream else { return };
    let mut reader = tokio::io::BufReader::new(stream).take(MAX_LINE as u64);
    let mut buf = Vec::new();
    loop {
        buf.clear();
        reader.set_limit(MAX_LINE as u64);
        match reader.read_until(b'\n', &mut buf).await {
            Ok(0) | Err(_) => break,
            Ok(_) => {}
        }
        let text = String::from_utf8_lossy(&buf);
        let line = text.trim_end_matches(['\n', '\r']).rsplit('\r').next().unwrap_or("").to_string();
        if line.is_empty() {
            continue;
        }
        let mut guard = job.lock().unwrap();
        let Some(j) = guard.as_mut().filter(|j| j.id == id) else { return };
        j.lines.push_back(line);
        if j.lines.len() > KEEP_LINES {
            j.lines.pop_front();
            j.first += 1;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::cli_llm::{providers, spec_for};
    use std::collections::HashMap;

    fn argv(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn install_command_comes_only_from_table() {
        for spec in providers() {
            let got = install_command_for(spec.id);
            match spec.install {
                InstallMethod::Npm { package, version } => {
                    let mut expect = argv(&["npm", "install", "-g"]);
                    if !npm_requires_lifecycle_scripts(package) {
                        expect.push("--ignore-scripts".into());
                    }
                    expect.push(format!("{package}@{version}"));
                    assert_eq!(got, Some(expect), "{}", spec.id);
                    assert_eq!(install_runs_scripts(&spec.install), npm_requires_lifecycle_scripts(package), "{}", spec.id);
                }
                InstallMethod::Brew { formula } => {
                    assert_eq!(got, Some(argv(&["brew", "install", formula])), "{}", spec.id);
                    assert!(!install_runs_scripts(&spec.install), "{}", spec.id);
                }
                InstallMethod::Page { .. } | InstallMethod::NoInstaller => {
                    assert_eq!(got, None, "{}", spec.id);
                    assert!(!install_runs_scripts(&spec.install), "{}", spec.id);
                }
            }
        }
        for not_in_table in ["", "nope", "claude-cli; rm -rf ~", "@evil/pkg", "../claude-cli", "CLAUDE-CLI"] {
            assert_eq!(install_command_for(not_in_table), None, "{not_in_table:?}");
        }
    }

    #[test]
    fn npm_command_pins_version() {
        let mut seen = 0;
        for spec in providers() {
            let Some(cmd) = install_command(&spec.install) else { continue };
            if cmd[0] != "npm" {
                continue;
            }
            seen += 1;
            assert_eq!(&cmd[1..3], &argv(&["install", "-g"])[..], "{}", spec.id);
            let package = cmd.last().unwrap();
            let needs_scripts = npm_requires_lifecycle_scripts(package.rsplit_once('@').unwrap().0);
            assert_eq!(cmd.iter().any(|a| a == "--ignore-scripts"), !needs_scripts, "{}", spec.id);
            let (name, version) = package.rsplit_once('@').unwrap_or_else(|| panic!("{}: {}", spec.id, package));
            assert!(!name.is_empty(), "{}", spec.id);
            let parts: Vec<&str> = version.split('.').collect();
            assert!(parts.len() == 3 && parts.iter().all(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit())), "{}: not an exact version: {version}", spec.id);
        }
        assert!(seen >= 7, "{seen} npm providers");
    }

    #[test]
    fn page_method_has_no_command() {
        let mut pages = 0;
        for spec in providers() {
            if let InstallMethod::Page { url } = spec.install {
                pages += 1;
                assert_eq!(install_command(&spec.install), None, "{}", spec.id);
                assert!(url.starts_with("https://"), "{}: {url}", spec.id);
                assert!(install_text(&spec).contains(url), "{}", spec.id);
            }
        }
        assert!(pages >= 3, "{pages} page providers");
        let cursor = spec_for("cursor-cli").unwrap();
        assert!(matches!(cursor.install, InstallMethod::Page { .. }), "a curl-to-bash installer is never run");
    }

    #[test]
    fn custom_cli_has_no_install() {
        let custom = spec_for("custom-cli").unwrap();
        assert_eq!(custom.install, InstallMethod::NoInstaller);
        assert_eq!(install_command(&custom.install), None);
        assert_eq!(install_text(&custom), "Set [llm] cli_command to the binary.");
    }

    #[test]
    fn install_text_names_the_exact_command() {
        let claude = spec_for("claude-cli").unwrap();
        assert!(install_text(&claude).contains("npm install -g @anthropic-ai/claude-code@2.1.352"), "{}", install_text(&claude));
        for spec in providers() {
            assert!(!install_text(&spec).is_empty(), "{}", spec.id);
        }
    }

    fn all_allowed() -> Vec<&'static str> {
        CHILD_ENV_ALLOWED.iter().chain(INSTALL_ENV_EXTRA).copied().collect()
    }

    #[test]
    fn install_env_is_exactly_allowed_set() {
        let parent: HashMap<String, String> = all_allowed().into_iter().map(|k| (k.to_string(), format!("v-{k}"))).collect();
        let env = install_env(&|k| parent.get(k).cloned(), Path::new("/opt/node/bin"));
        let mut names: Vec<&str> = env.iter().map(|(k, _)| k.as_str()).collect();
        names.sort_unstable();
        let mut expected = all_allowed();
        expected.sort_unstable();
        assert_eq!(names, expected);
        let literal = [
            "HOME", "HOMEBREW_CACHE", "HOMEBREW_CELLAR", "HOMEBREW_PREFIX", "HOMEBREW_REPOSITORY", "HTTPS_PROXY", "HTTP_PROXY", "LANG", "NO_PROXY", "NPM_CONFIG_CACHE", "NPM_CONFIG_PREFIX", "NPM_CONFIG_REGISTRY", "PATH", "SSL_CERT_FILE", "USER",
            "npm_config_cache", "npm_config_prefix", "npm_config_registry",
        ];
        let mut literal = literal.to_vec();
        literal.sort_unstable();
        assert_eq!(names, literal, "the allowed set changed: update the design's safety row too");
        let path = &env.iter().find(|(k, _)| k == "PATH").unwrap().1;
        assert_eq!(std::env::split_paths(path).collect::<Vec<_>>(), [Path::new("/opt/node/bin"), Path::new("v-PATH")]);
    }

    #[test]
    fn install_path_keeps_every_folder_of_this_system() {
        let folders = if cfg!(windows) { [r"C:\Program Files\nodejs", r"C:\Windows\System32"] } else { ["/usr/local/bin", "/usr/bin"] };
        let parent = std::env::join_paths(folders).unwrap().into_string().unwrap();
        let program = Path::new(if cfg!(windows) { r"D:\npm" } else { "/opt/npm" });
        let env = install_env(&|k| (k == "PATH").then(|| parent.clone()), program);
        let path = &env.iter().find(|(k, _)| k == "PATH").unwrap().1;
        assert_eq!(std::env::split_paths(path).collect::<Vec<_>>(), [program, Path::new(folders[0]), Path::new(folders[1])]);
        let env = install_env(&|k| (k == "PATH").then(String::new), program);
        assert_eq!(env, [("PATH".to_string(), program.display().to_string())], "an empty entry would mean the current folder");
    }

    #[test]
    fn install_env_has_no_github_token_or_heron_key() {
        let secrets = ["GITHUB_TOKEN", "GH_TOKEN", "HERON_API_KEY", "HERON_HOME", "OPENROUTER_API_KEY", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "NPM_TOKEN", "NODE_OPTIONS", "AWS_SECRET_ACCESS_KEY"];
        let mut parent: HashMap<String, String> = all_allowed().into_iter().map(|k| (k.to_string(), "x".to_string())).collect();
        for s in secrets {
            parent.insert(s.to_string(), "secret".to_string());
        }
        let env = install_env(&|k| parent.get(k).cloned(), Path::new("/b"));
        for s in secrets {
            assert!(!env.iter().any(|(k, _)| k == s), "{s} reached the child");
        }
        assert!(!env.iter().any(|(_, v)| v == "secret"));
    }

    #[test]
    fn eacces_maps_to_prefix_hint() {
        let lines = vec!["npm error code EACCES".to_string(), "npm error syscall mkdir".to_string(), "npm error path /usr/local/lib/node_modules".to_string()];
        let msg = map_error(&lines, Some(243)).expect("a known failure");
        assert!(msg.contains("npm config set prefix"), "{msg}");
        assert!(msg.contains("permission"), "{msg}");
        assert_eq!(map_error(&["some other failure".to_string()], Some(1)), None);
        assert_eq!(map_error(&lines, Some(0)), None, "a success has no error");
    }

    type Spawned = (PathBuf, Vec<String>, Vec<(String, String)>);

    /// A runner whose child is `sh -c script`, whatever the argv says.
    struct FakeRunner {
        script: String,
        tools: bool,
        found: Mutex<Option<PathBuf>>,
        spawned: Mutex<Vec<Spawned>>,
        parent: HashMap<String, String>,
    }

    impl FakeRunner {
        fn new(script: &str) -> Arc<Self> {
            Arc::new(FakeRunner { script: script.to_string(), tools: true, found: Mutex::new(None), spawned: Default::default(), parent: HashMap::new() })
        }
    }

    impl InstallRunner for FakeRunner {
        fn resolve(&self, tool: &str) -> Option<PathBuf> {
            self.tools.then(|| PathBuf::from(format!("/fake/bin/{tool}")))
        }
        fn spawn(&self, program: &Path, args: &[String], env: &[(String, String)]) -> std::io::Result<tokio::process::Child> {
            self.spawned.lock().unwrap().push((program.to_path_buf(), args.to_vec(), env.to_vec()));
            let mut cmd = tokio::process::Command::new("/bin/sh");
            cmd.arg("-c").arg(&self.script).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped());
            #[cfg(unix)]
            cmd.process_group(0);
            cmd.spawn()
        }
        fn detect(&self, _binary: &str) -> Option<PathBuf> {
            self.found.lock().unwrap().clone()
        }
        fn parent_env(&self, key: &str) -> Option<String> {
            self.parent.get(key).cloned()
        }
    }

    #[cfg(unix)]
    async fn wait_done(installs: &Installs, id: &str) -> Value {
        for _ in 0..200 {
            let s = installs.status(id, 0).expect("a job");
            if s["done"] == true {
                return s;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        panic!("the install did not finish");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_runs_the_table_command_and_streams_output() {
        let runner = FakeRunner::new("echo out-line; echo err-line >&2");
        let installs = Installs::new(runner.clone());
        let claude = spec_for("claude-cli").unwrap();
        installs.start(&claude).unwrap();
        let s = wait_done(&installs, "claude-cli").await;
        let mut lines: Vec<String> = s["lines"].as_array().unwrap().iter().map(|l| l.as_str().unwrap().to_string()).collect();
        lines.sort();
        assert_eq!(lines, ["err-line", "out-line"]);
        assert_eq!(s["exit_code"], 0);
        let spawned = runner.spawned.lock().unwrap();
        assert_eq!(spawned[0].0, PathBuf::from("/fake/bin/npm"));
        assert_eq!(spawned[0].1, argv(&["install", "-g", "@anthropic-ai/claude-code@2.1.352"]));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_success_redetects() {
        let runner = FakeRunner::new("echo done");
        let installs = Installs::new(runner.clone());
        let claude = spec_for("claude-cli").unwrap();
        *runner.found.lock().unwrap() = Some(PathBuf::from("/fake/bin/claude"));
        installs.start(&claude).unwrap();
        let ok = wait_done(&installs, "claude-cli").await;
        assert_eq!((ok["installed"].clone(), ok["error"].clone()), (json!(true), Value::Null));

        *runner.found.lock().unwrap() = None;
        installs.start(&claude).unwrap();
        let missing = wait_done(&installs, "claude-cli").await;
        assert_eq!(missing["installed"], false);
        assert!(missing["error"].as_str().unwrap().contains("claude"), "{missing}");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_failure_reports_the_exit_code() {
        let runner = FakeRunner::new("echo npm error code EACCES; exit 243");
        let installs = Installs::new(runner);
        installs.start(&spec_for("codex-cli").unwrap()).unwrap();
        let s = wait_done(&installs, "codex-cli").await;
        assert_eq!(s["exit_code"], 243);
        assert!(s["error"].as_str().unwrap().contains("npm config set prefix"), "{s}");
        assert_eq!(s["installed"], Value::Null, "nothing to re-detect after a failure");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_output_reports_dropped_lines() {
        let runner = FakeRunner::new("i=0; while [ $i -lt 700 ]; do echo line $i; i=$((i+1)); done");
        let installs = Installs::new(runner);
        installs.start(&spec_for("codex-cli").unwrap()).unwrap();
        let s = wait_done(&installs, "codex-cli").await;
        let lines = s["lines"].as_array().unwrap();
        assert_eq!(lines.len(), 500);
        assert_eq!(lines[0], "line 200");
        assert_eq!(s["next"], 700);
        assert_eq!(s["dropped"], true);
        let tail = installs.status("codex-cli", 690).unwrap();
        assert_eq!((tail["dropped"].clone(), tail["lines"].as_array().unwrap().len()), (json!(false), 10));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_refuses_a_second_job_and_a_page() {
        let runner = FakeRunner::new("sleep 30");
        let installs = Installs::new(runner);
        installs.start(&spec_for("claude-cli").unwrap()).unwrap();
        assert_eq!(installs.start(&spec_for("codex-cli").unwrap()), Err(StartError::Busy));
        assert!(matches!(installs.start(&spec_for("cursor-cli").unwrap()), Err(StartError::PageOnly(Some(_)))));
        assert_eq!(installs.start(&spec_for("custom-cli").unwrap()), Err(StartError::PageOnly(None)));
        assert!(installs.cancel("claude-cli"));
        wait_done(&installs, "claude-cli").await;
        assert!(!installs.cancel("claude-cli"), "nothing left to cancel");
    }

    #[tokio::test]
    async fn install_needs_npm_or_brew() {
        let runner = Arc::new(FakeRunner { script: "true".into(), tools: false, found: Mutex::new(None), spawned: Default::default(), parent: HashMap::new() });
        let installs = Installs::new(runner);
        assert!(matches!(installs.start(&spec_for("claude-cli").unwrap()), Err(StartError::Needs { need: "node", .. })));
        assert!(matches!(installs.start(&spec_for("goose-cli").unwrap()), Err(StartError::Needs { need: "brew", .. })));
        assert!(installs.status("claude-cli", 0).is_none(), "a refused start leaves no job");
    }

    #[cfg(unix)]
    async fn cancel_kills_the_whole_group(script: &str, grace: Duration) {
        let dir = tempfile::tempdir().unwrap();
        let pidfile = dir.path().join("grandchild.pid");
        let runner = FakeRunner::new(&script.replace("PIDFILE", pidfile.to_str().unwrap()));
        let installs = Installs::new(runner);
        installs.set_grace(grace);
        installs.start(&spec_for("claude-cli").unwrap()).unwrap();
        let mut pid = 0;
        for _ in 0..100 {
            if let Some(p) = std::fs::read_to_string(&pidfile).ok().and_then(|s| s.trim().parse::<i32>().ok()) {
                pid = p;
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(pid > 0, "the grandchild never started");
        assert_eq!(unsafe { libc::kill(pid, 0) }, 0, "alive before cancel");
        assert!(installs.cancel("claude-cli"));
        let s = wait_done(&installs, "claude-cli").await;
        assert_eq!(s["error"], "Cancelled.");
        let mut gone = false;
        for _ in 0..100 {
            if unsafe { libc::kill(pid, 0) } != 0 {
                gone = true;
                break;
            }
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
        assert!(gone, "the grandchild survived cancel");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_cancel_kills_process_group() {
        cancel_kills_the_whole_group("sleep 300 & echo $! > PIDFILE; wait", Duration::from_secs(3)).await;
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn install_cancel_escalates_to_kill_when_term_is_ignored() {
        cancel_kills_the_whole_group("trap '' TERM; sleep 300 & echo $! > PIDFILE; wait; wait", Duration::from_millis(300)).await;
    }

    #[test]
    fn real_runner_passes_only_the_allowed_environment() {
        let real = RealRunner;
        assert_eq!(real.parent_env("HERON_TEST_DEFINITELY_UNSET_VARIABLE"), None);
        assert!(real.resolve("definitely-not-a-tool-xyz").is_none());
    }
}

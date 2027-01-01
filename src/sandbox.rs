//! Operating-system sandbox for commands the agent runs, for the CLI providers it spawns, and for
//! the MCP servers it starts over stdio.
//!
//! Pattern matching on a command line can be fooled; the operating system cannot. On macOS every shell
//! command, every CLI provider child, and every stdio MCP server runs inside a Seatbelt profile built
//! by [`seatbelt_profile`] (MCP uses [`seatbelt_mcp_profile`]):
//!   - reads are denied by default under the user roots (`$HOME`, `/Users`, `/Volumes`) and Heron's
//!     own home. The working folder (or the CLI's run folder), folders the user granted and the
//!     toolchain folders builds and git need are opened again; Refused paths and secrets are then
//!     denied again, whatever the command line says. An MCP server gets its executable's folder, its
//!     working folder and the folders its settings declare, and nothing of Heron's home is reopened;
//!   - writes are allowed only in the working folder, temporary folders and a few tool caches (for a
//!     CLI: only its run folder and its own config folders; for an MCP server: its working folder,
//!     temporary folders and the folders its settings declare).
//!
//! Linux uses bubblewrap for the shell and for stdio MCP servers when a root-owned `/usr/bin/bwrap` or
//! `/usr/local/bin/bwrap` is installed, with today's rules, and says once that commands run unsandboxed
//! when not. A CLI is wrapped only by Seatbelt. Windows has no equivalent here yet. On macOS a missing
//! sandbox is not a fallback: [`required`] is true, and the callers refuse to run commands, CLIs or
//! MCP servers without one.

use crate::cli_llm::{CliSpec, CredentialStore};
use crate::config::Config;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;

#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Kind {
    None,
    Bubblewrap,
    Seatbelt,
}

impl Kind {
    pub fn name(&self) -> &'static str {
        match self {
            Kind::None => "none",
            Kind::Bubblewrap => "bubblewrap",
            Kind::Seatbelt => "seatbelt",
        }
    }
}

/// The sandbox programs by absolute path, for the probe and for every wrapped command. A bare name is
/// looked up on PATH (Heron's own for the probe, the child's for a command), so a program of the same
/// name earlier on it would run instead.
const SANDBOX_EXEC: &str = "/usr/bin/sandbox-exec";
/// The only places bubblewrap is taken from. A candidate must also pass [`trusted_program`].
#[cfg(any(target_os = "linux", all(test, unix)))]
const BWRAP_CANDIDATES: &[&str] = &["/usr/bin/bwrap", "/usr/local/bin/bwrap"];

/// A command sees and signals only the processes it started, and holds no capability. Some containers
/// allow no new `/proc`; there bubblewrap runs without these.
const BWRAP_APART: &[&str] = &["--unshare-user", "--unshare-pid", "--proc", "/proc", "--cap-drop", "ALL"];

/// What the probe found: the sandbox and the exact program it checked, which [`wrap`] then runs.
struct Probed {
    kind: Kind,
    program: PathBuf,
    /// Whether bubblewrap can give a command a list of processes of its own ([`BWRAP_APART`]).
    apart: bool,
}

/// The program at `candidate` when it can be trusted: its real path is an executable file, and that
/// file and every folder above it have an owner `owner_ok` accepts (root, in use) and are writable by
/// no group or other user. Anyone who could replace the file, or a folder on its path, could run their
/// own program in place of the sandbox.
#[cfg(any(target_os = "linux", all(test, unix)))]
fn trusted_program(candidate: &Path, owner_ok: impl Fn(u32) -> bool) -> Option<PathBuf> {
    use std::os::unix::fs::MetadataExt;
    let real = std::fs::canonicalize(candidate).ok()?;
    let meta = std::fs::metadata(&real).ok()?;
    if !meta.is_file() || meta.mode() & 0o111 == 0 {
        return None;
    }
    let safe = |p: &Path| std::fs::metadata(p).is_ok_and(|m| owner_ok(m.uid()) && m.mode() & 0o022 == 0);
    real.ancestors().all(safe).then_some(real)
}

fn probe() -> Probed {
    let ok = |program: &Path, args: &[&str]| std::process::Command::new(program).args(args).stdin(std::process::Stdio::null()).output().map(|o| o.status.success()).unwrap_or(false);
    #[cfg(target_os = "linux")]
    {
        let found = BWRAP_CANDIDATES.iter().find_map(|c| trusted_program(Path::new(c), |uid| uid == 0));
        if let Some(program) = found {
            let base = ["--ro-bind", "/", "/", "--dev-bind", "/dev", "/dev", "--tmpfs", "/tmp"];
            let apart = ok(&program, &[&base, BWRAP_APART, &["true"]].concat());
            if apart || ok(&program, &[&base[..], &["true"]].concat()) {
                return Probed { kind: Kind::Bubblewrap, program, apart };
            }
        }
        // Linux runs commands without a sandbox when there is none (docs/designs/heron-v1.md), so say so once.
        eprintln!("heron: no usable bubblewrap owned by root at {}, so shell commands run without a sandbox", BWRAP_CANDIDATES.join(" or "));
    }
    if cfg!(target_os = "macos") && ok(Path::new(SANDBOX_EXEC), &["-p", "(version 1)(allow default)", "/usr/bin/true"]) {
        return Probed { kind: Kind::Seatbelt, program: PathBuf::from(SANDBOX_EXEC), apart: false };
    }
    Probed { kind: Kind::None, program: PathBuf::new(), apart: false }
}

fn probed() -> &'static Probed {
    static PROBED: OnceLock<Probed> = OnceLock::new();
    PROBED.get_or_init(probe)
}

/// Which sandbox this computer offers (checked once).
pub fn available() -> Kind {
    probed().kind
}

/// The sandbox in effect for this configuration.
pub fn active(cfg: &Config) -> Kind {
    let off = cfg.agent.sandbox.eq_ignore_ascii_case("off") || std::env::var("HERON_SANDBOX").map(|v| v.eq_ignore_ascii_case("off")).unwrap_or(false);
    if off { Kind::None } else { available() }
}

/// Whether this account and this bubblewrap give a server's commands a sandbox of full strength. It
/// comes from a user namespace, which bubblewrap makes only for an ordinary account it runs as itself.
#[cfg(target_os = "linux")]
pub fn fit_for_server() -> anyhow::Result<()> {
    use std::os::unix::fs::MetadataExt;
    // SAFETY: geteuid has no preconditions and cannot fail.
    if unsafe { libc::geteuid() } == 0 {
        anyhow::bail!("Heron does not run as a server from the root account. Give it an account of its own (packaging/server/setup.sh does this).");
    }
    let Probed { program, apart, .. } = probed();
    if !apart {
        anyhow::bail!("This computer does not let bubblewrap keep a command away from Heron's own processes. Allow user namespaces, or run Heron outside a container.");
    }
    if std::fs::metadata(program)?.mode() & 0o4000 != 0 {
        anyhow::bail!("{} is set to run as root, which weakens the sandbox. Turn that off with: sudo chmod u-s {}", program.display(), program.display());
    }
    Ok(())
}

/// Must commands and CLIs run inside the sandbox? True on macOS: with the sandbox off there, the shell
/// and CLI providers are refused instead of run unsandboxed (Q11). Elsewhere they run as before.
pub fn required() -> bool {
    cfg!(target_os = "macos")
}

/// The network rules of a shell command under the egress allowlist.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct EgressRules {
    /// Loopback ports the command may not reach.
    pub deny_ports: Vec<u16>,
}

/// What a sandbox is for.
#[derive(Debug, Clone)]
pub enum Profile<'a> {
    /// A shell command. `grants` are the folders and single paths the user granted for reading.
    /// `protect` is the scan of the working folder, `egress` the network rules (`None`: open), and
    /// `toolchain` the Rust toolchain's state, whose changed toolchains are read-denied.
    Shell { grants: Vec<ReadGrant>, protect: crate::protect::Scan, egress: Option<EgressRules>, toolchain: crate::toolchain::ToolchainState },
    /// A CLI provider child. `binary_dir` is the install folder of its binary. `extra_read` holds the
    /// interpreter's folder when the binary is a script.
    Cli { spec: &'a CliSpec, binary_dir: PathBuf, extra_read: Vec<PathBuf> },
    /// An MCP server started over stdio. `command_dir` is the folder of its executable. `read` and
    /// `write` are the extra paths its settings declare. Heron's home, Refused paths and secrets stay
    /// closed even when one of those paths names them. `egress` is the network rules (`None`: open).
    Mcp { command_dir: PathBuf, read: Vec<PathBuf>, write: Vec<PathBuf>, egress: Option<EgressRules>, database_dirs: Vec<PathBuf> },
}

/// The mach services of the Keychain (securityd). Denied to shell commands, so a command cannot
/// ask securityd for a Keychain item without touching any file. No CLI profile denies them: the
/// Security framework loads the system root certificates through securityd, and without them a CLI
/// such as codex-cli cannot verify TLS.
pub const KEYCHAIN_SERVICES: &[&str] = &["com.apple.SecurityServer", "com.apple.securityd.xpc", "com.apple.security.keychaind", "com.apple.securityd"];

/// Trust evaluation. These services load system roots and do not return Keychain items.
/// Jailed MCP servers may look them up so process startup and TLS fail closed instead of waiting.
pub const TRUST_SERVICES: &[&str] = &["com.apple.trustd", "com.apple.trustd.agent"];

/// Keychain item services denied to a jailed MCP server, including the agent the Security
/// framework falls through to. A deny of `securityd` alone does not fail the call: the framework
/// waits on `com.apple.security.agent` for a prompt that never arrives, which is the startup stall.
pub const MCP_KEYCHAIN_SERVICES: &[&str] = &["com.apple.SecurityServer", "com.apple.securityd", "com.apple.securityd.xpc", "com.apple.security.keychaind", "com.apple.security.agent"];

/// The last rule of every profile: no asking LaunchServices or Apple Events to start a program, which
/// would run it outside the sandbox (`open -g -j <app the command wrote>`).
pub const LAUNCH_SERVICES: &str = "(deny mach-lookup (global-name \"com.apple.coreservices.launchservicesd\") (global-name-prefix \"com.apple.lsd.\") (global-name \"com.apple.coreservices.appleevents\") (global-name \"com.apple.coreservices.quarantine-resolver\"))";

/// launchd starts a job submitted with `launchctl submit` outside the submitter's sandbox; it asks the
/// sandbox about `job-creation` first, so this rule refuses the submission.
pub const JOB_CREATION: &str = "(deny job-creation)";

/// Folders named inside a multi-part secret pattern. Each one is write-denied itself, so it cannot be
/// renamed and take a secret out of its pattern (`mv .config c2` defeating `.config/gh/hosts.yml`).
/// New files inside them can still be created.
pub const SEATBELT_SECRET_FOLDERS: &[&str] = &[r"^.*/\.config$", r"^.*/\.config/gh$", r"^.*/\.config/git$", r"^.*/\.config/gcloud$", r"^.*/\.heron$", r"^.*/\.local$", r"^.*/\.local/share$", r"^.*/\.local/share/fish$"];

/// The secret check (`permissions::sensitive_path`) as Seatbelt regular expressions, written in lower
/// case: [`seatbelt_regex`] makes each one case-insensitive, as the original is. Seatbelt sees absolute
/// paths, so `(^|/)` becomes `/`. Left out on purpose: `^/(proc|sys|dev)/` (a read deny on `/dev` would
/// block `/dev/null`, `/dev/urandom` and the terminal) and the `^/etc/...` alternatives (every command
/// reads `/etc`). `seatbelt_secret_patterns_match_the_secret_check` checks the list against the original.
pub const SEATBELT_SECRET_PATTERNS: &[&str] = &[
    r"^.*/(\.ssh|\.aws|\.gnupg|\.kube|\.docker|\.config/gcloud)(/.*)?$",
    r"^.*/\.env(\.[-a-z0-9_.]+)?$",
    r"^.*/(id_rsa|id_ed25519|id_ecdsa)(\.pub)?$",
    r"^.*/\.(netrc|npmrc|pypirc|git-credentials)$",
    r"^.*credentials(\.json)?$",
    r"^.*\.pem$",
    r"^.*\.key$",
    r"^.*/heron\.db(-wal|-shm)?$",
    r"^.*/\.heron/secrets\.json$",
    r"^.*/\.config/gh/hosts\.yml$",
    r"^.*/\.config/git/credentials$",
    r"^.*credentials\.toml$",
    r"^.*/\.(bash|zsh|sh|python|node_repl|psql|mysql|sqlite)_history$",
    r"^.*/\.lesshst$",
    r"^.*/\.zsh_sessions(/.*)?$",
    r"^.*/\.local/share/fish/fish_history$",
    r"^.*/(login data|login data for account|cookies|web data)(-journal)?$",
    r"^.*/[^/]*passwords?[^/]*\.csv$",
    r"^.*/logins\.csv$",
    r"^.*\.1pux$",
    r"^.*/[^/]*(bitwarden|lastpass|dashlane|nordpass|proton ?pass|keepass|1password)[^/]*\.(csv|json|zip)$",
    r"^.*\.(p8|p12|pfx)$",
    r"^.*/\.?heron-signing(/.*)?$",
];

/// Public CA bundles. The `.pem` secret pattern would deny them, and without them TLS fails before any
/// host matters: curl, git and cargo read `/etc/ssl/cert.pem`, npm Homebrew's, and pip certifi's.
pub const CA_BUNDLES: &[&str] = &[
    "/etc/ssl/cert.pem",
    "/private/etc/ssl/cert.pem",
    "/opt/homebrew/etc/ca-certificates/cert.pem",
    "/opt/homebrew/etc/openssl@3/cert.pem",
    "/usr/local/etc/ca-certificates/cert.pem",
    "/usr/local/etc/openssl@3/cert.pem",
];

/// certifi's bundle, wherever a Python environment keeps it.
pub const CERTIFI_BUNDLE: &str = r"^.*/certifi/cacert\.pem$";

/// The read allow for [`CA_BUNDLES`] and [`CERTIFI_BUNDLE`], placed after the secret rules so it wins
/// over `.pem`. Reads only: the bundles stay write-denied.
fn ca_bundles() -> String {
    let paths: Vec<PathBuf> = CA_BUNDLES.iter().map(PathBuf::from).collect();
    format!("(allow file-read*{} (regex #\"{CERTIFI_BUNDLE}\"))\n", literals(&paths))
}

/// Folders under the home folder that builds, package managers and git need to read. Kept in step with
/// `docs/cli-providers.md`. A folder is added only when the build check
/// (`build_and_git_still_work_under_deny_default_reads`) needs it.
pub const TOOLCHAIN_DIRS: &[&str] = &[
    ".config/git",
    ".cargo",
    ".rustup",
    ".npm",
    ".nvm",
    ".local/bin",
    ".local/share/uv",
    ".cache/uv",
    ".cache/pip",
    "Library/Caches/Homebrew",
    "Library/Caches/pip",
];

/// A Seatbelt pattern made case-insensitive: every ASCII letter outside a bracket expression becomes
/// `[xX]`. Inside brackets, a lower-case range gains its upper-case twin.
pub fn seatbelt_regex(pattern: &str) -> String {
    let mut out = String::new();
    let mut chars = pattern.chars().peekable();
    let mut in_bracket = false;
    while let Some(c) = chars.next() {
        match c {
            '\\' => {
                out.push(c);
                if let Some(next) = chars.next() {
                    out.push(next);
                }
            }
            '[' if !in_bracket => {
                in_bracket = true;
                out.push(c);
            }
            ']' if in_bracket => {
                in_bracket = false;
                out.push(c);
            }
            'a'..='z' if in_bracket => {
                out.push(c);
                if chars.peek() == Some(&'-') {
                    // A range such as `a-z`: add `A-Z` after it.
                    chars.next();
                    let end = chars.next().unwrap_or(c);
                    out.push('-');
                    out.push(end);
                    out.push(c.to_ascii_uppercase());
                    out.push('-');
                    out.push(end.to_ascii_uppercase());
                } else {
                    out.push(c.to_ascii_uppercase());
                }
            }
            c if c.is_ascii_alphabetic() && !in_bracket => {
                out.push('[');
                out.push(c.to_ascii_lowercase());
                out.push(c.to_ascii_uppercase());
                out.push(']');
            }
            c => out.push(c),
        }
    }
    out
}

fn existing(paths: impl IntoIterator<Item = PathBuf>) -> Vec<PathBuf> {
    paths.into_iter().filter(|p| p.exists()).map(|p| dunce::canonicalize(&p).unwrap_or(p)).collect()
}

/// Folders a command may write to besides the working folder: caches that builds and package managers need.
fn writable_extras(home: &Path) -> Vec<PathBuf> {
    existing([".cache", ".cargo/registry", ".cargo/git", ".npm", ".rustup/toolchains", "Library/Caches"].iter().map(|d| home.join(d)))
}

/// Folders and files under the home folder that hold keys, logins or shell history.
const LINUX_SECRETS: &[&str] = &[
    ".ssh", ".aws", ".gnupg", ".kube", ".docker", ".config/gcloud", ".netrc", ".git-credentials", ".config/gh/hosts.yml", ".config/git/credentials", ".npmrc", ".pypirc",
    ".cargo/credentials", ".cargo/credentials.toml", ".bash_history", ".zsh_history", ".sh_history", ".python_history", ".node_repl_history", ".psql_history", ".mysql_history",
    ".sqlite_history", ".lesshst", ".local/share/fish/fish_history", ".heron-signing", "Documents/heron-signing",
    ".mozilla", ".config/google-chrome", ".config/chromium", ".config/BraveSoftware", ".config/microsoft-edge", ".local/share/keyrings",
    ".config/vivaldi", ".config/opera", ".thunderbird", ".password-store", ".local/share/kwalletd",
    // Programs installed as a snap or a Flatpak keep their profiles here.
    "snap/firefox", "snap/chromium", "snap/brave", "snap/opera", "snap/thunderbird", ".var/app",
];

/// Where other programs of this account listen. A read-only folder does not stop a connection to a
/// socket in it, and these programs start commands of their own or act with the owner's keys.
const LINUX_SOCKETS: &[&str] = &[
    "/run/user", "/run/docker.sock", "/run/podman", "/run/containerd", "/run/crio", "/run/buildkit", "/run/libvirt", "/run/incus", "/var/lib/incus/unix.socket", "/var/lib/lxd/unix.socket",
    "/var/snap/lxd/common/lxd/unix.socket",
];

/// What every bubblewrap command line starts with.
fn bwrap_base() -> Vec<String> {
    let mut a: Vec<String> = ["--die-with-parent", "--ro-bind", "/", "/", "--dev-bind", "/dev", "/dev", "--tmpfs", "/tmp", "--unsetenv", "XDG_RUNTIME_DIR"].iter().chain(if probed().apart { BWRAP_APART } else { &[] }).map(|x| (*x).to_string()).collect();
    cover(&mut a, &existing(LINUX_SOCKETS.iter().map(PathBuf::from)));
    a
}

/// Put an empty folder or file over each path.
fn cover(a: &mut Vec<String>, paths: &[PathBuf]) {
    for path in paths {
        let shown = path.to_string_lossy().to_string();
        if path.is_dir() {
            a.extend(["--tmpfs".to_string(), shown]);
        } else {
            a.extend(["--ro-bind".to_string(), "/dev/null".to_string(), shown]);
        }
    }
}

/// Keep what decides which programs git starts (hooks, configuration) from being changed in the
/// repositories of the working folder. Every folder on the way is mounted on itself, so it can't be
/// renamed to make room for another one.
fn hold_repositories(a: &mut Vec<String>, workdir: &Path, repos: &[crate::protect::Repo]) {
    let mut mounted: Vec<PathBuf> = vec![workdir.to_path_buf()];
    let mut mount = |flag: &str, path: &Path| {
        let real = std::fs::symlink_metadata(path).is_ok_and(|m| !m.is_symlink());
        if real && path.starts_with(workdir) && !mounted.iter().any(|m| m == path) {
            let shown = path.to_string_lossy().to_string();
            a.extend([flag.to_string(), shown.clone(), shown]);
            mounted.push(path.to_path_buf());
        }
    };
    for repo in repos {
        let mut above: Vec<&Path> = repo.entry.ancestors().skip(1).take_while(|p| p.starts_with(workdir)).collect();
        above.reverse();
        for folder in above {
            mount("--bind-try", folder);
        }
        mount(if repo.entry.is_dir() { "--bind-try" } else { "--ro-bind-try" }, &repo.entry);
        for part in crate::protect::repo_paths(repo).into_iter().skip(1) {
            mount("--ro-bind-try", &part);
        }
    }
}

/// An empty file no one may read. Put over a secret in the working folder it gives "Permission denied",
/// as macOS does, so `git add` stops with an error and never records an empty copy.
fn unreadable_file(cfg: &Config) -> PathBuf {
    let path = cfg.home.join("unreadable");
    #[cfg(unix)]
    {
        use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
        let _ = std::fs::create_dir_all(&cfg.home);
        let _ = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o000).open(&path);
        if std::fs::symlink_metadata(&path).is_ok_and(|m| m.is_file() && m.len() == 0 && m.permissions().mode() & 0o777 == 0) {
            return path;
        }
    }
    #[cfg(not(unix))]
    let _ = path;
    PathBuf::from("/dev/null")
}

/// Folders a command must not even read (the Linux sandbox).
fn hidden(cfg: &Config, home: &Path, workspace: &Path) -> Vec<PathBuf> {
    let mut v = existing(LINUX_SECRETS.iter().map(|d| home.join(d)).chain([cfg.home.clone()]).chain(crate::file_vault::key_folder()));
    // Never hide the folder we are working in (or one of its parents).
    v.retain(|p| !workspace.starts_with(p));
    v
}

fn sbpl_quote(p: &Path) -> String {
    format!("\"{}\"", p.to_string_lossy().replace('\\', "\\\\").replace('"', "\\\""))
}

/// A path as written and its canonical form when that differs (`/var/...` and `/private/var/...`), so
/// a rule matches whichever the kernel reports.
pub(crate) fn both_forms(p: &Path) -> Vec<PathBuf> {
    let mut v = vec![p.to_path_buf()];
    if let Ok(real) = dunce::canonicalize(p) {
        if real != p {
            v.push(real);
        }
    }
    v
}

/// The `subpath` filters of one rule: each path as written and canonical, then each of those under its
/// other macOS name (`/System/Volumes/Data/Users/x` for `/Users/x`, and back), so a rule cannot be
/// stepped around through the firmlink alias.
pub(crate) fn subpaths<'a>(paths: impl IntoIterator<Item = &'a PathBuf>) -> String {
    filters("subpath", paths)
}

/// The `literal` filters of one rule, in the same forms as [`subpaths`]: the path itself, never
/// anything under it.
pub(crate) fn literals<'a>(paths: impl IntoIterator<Item = &'a PathBuf>) -> String {
    filters("literal", paths)
}

fn filters<'a>(kind: &str, paths: impl IntoIterator<Item = &'a PathBuf>) -> String {
    let mut seen: Vec<PathBuf> = vec![];
    for p in paths {
        for form in both_forms(p) {
            if !seen.contains(&form) {
                seen.push(form);
            }
        }
    }
    let aliases: Vec<PathBuf> = seen.iter().filter_map(|p| data_volume_alias(p)).collect();
    for alias in aliases {
        if !seen.contains(&alias) {
            seen.push(alias);
        }
    }
    seen.iter().map(|p| format!(" ({kind} {})", sbpl_quote(p))).collect()
}

/// Every ancestor of a Refused path that lies inside a writable folder, the writable folder included.
/// Each gets a write deny of its own, so a command cannot rename it and carry the Refused path out
/// from under its rule.
fn refused_ancestors(refused: &[PathBuf], writable: &[PathBuf]) -> Vec<PathBuf> {
    let writable: Vec<PathBuf> = writable.iter().flat_map(|w| both_forms(w)).collect();
    let mut out: Vec<PathBuf> = vec![];
    for r in refused.iter().flat_map(|r| both_forms(r)) {
        for w in writable.iter().filter(|w| r.starts_with(w) && r != **w) {
            for ancestor in r.ancestors().skip(1).take_while(|a| a.starts_with(w)) {
                if !out.iter().any(|o| o == ancestor) {
                    out.push(ancestor.to_path_buf());
                }
            }
        }
    }
    out
}

/// The other name of an absolute path on macOS: under `/System/Volumes/Data` or out from under it.
pub(crate) fn data_volume_alias(p: &Path) -> Option<PathBuf> {
    if let Some(stripped) = crate::permissions::without_data_volume(p) {
        return Some(stripped);
    }
    let rest = p.strip_prefix("/").ok()?;
    (!rest.as_os_str().is_empty()).then(|| Path::new(crate::permissions::DATA_VOLUME).join(rest))
}

fn tilde(raw: &str, home: &Path) -> PathBuf {
    if raw == "~" {
        home.to_path_buf()
    } else if let Some(rest) = raw.strip_prefix("~/") {
        home.join(rest)
    } else {
        PathBuf::from(raw)
    }
}

/// A CLI's own config folders: its registry `config_dirs`, plus, for a CLI that takes a config-folder
/// variable, that variable's value, and `llm.cli_config_dir` when this CLI is the configured provider.
/// A too-broad value (`~`, `/`, a parent of the home folder, a relative path) is left out: it would
/// open everything under it.
pub fn own_config_dirs(cfg: &Config, spec: &CliSpec, home: &Path) -> Vec<PathBuf> {
    let mut dirs: Vec<PathBuf> = spec.config_dirs.iter().map(|d| tilde(d, home)).collect();
    if let Some(var) = spec.config_dir_env {
        let mut overrides: Vec<PathBuf> = vec![];
        if let Ok(value) = std::env::var(var) {
            if !value.trim().is_empty() {
                overrides.push(tilde(value.trim(), home));
            }
        }
        if cfg.llm.provider.trim() == spec.id && !cfg.llm.cli_config_dir.trim().is_empty() {
            overrides.push(PathBuf::from(crate::cli_llm::normalize_config_dir(cfg.llm.cli_config_dir.trim())));
        }
        dirs.extend(overrides.into_iter().filter(|d| !crate::permissions::too_broad(d)));
    }
    dirs
}

/// Files the user's git configuration points git at (`core.excludesFile`, `core.attributesFile`, and
/// `include.path` / `includeIf` paths), read from `~/.gitconfig` and `~/.config/git/config`. Git stops
/// with "cannot use ... as an exclude file" when it cannot read the excludes file it was told to use,
/// so these are readable by shell commands; Refused and secret paths are still denied after them. An
/// included file is kept only when `classify_path` finds it neither Refused nor secret.
pub fn git_config_files(cfg: &Config, home: &Path, workdir: &Path) -> Vec<PathBuf> {
    let mut out = vec![];
    for config in [home.join(".gitconfig"), home.join(".config/git/config")] {
        let Ok(text) = std::fs::read_to_string(&config) else { continue };
        let mut section = String::new();
        for line in text.lines() {
            let line = line.trim();
            if line.starts_with('[') {
                section = line.trim_start_matches('[').split([']', ' ', '"']).next().unwrap_or("").to_ascii_lowercase();
                continue;
            }
            let Some((key, value)) = line.split_once('=') else { continue };
            let key = key.trim().to_ascii_lowercase();
            let core = section == "core" && (key == "excludesfile" || key == "attributesfile");
            let include = (section == "include" || section == "includeif") && key == "path";
            if !core && !include {
                continue;
            }
            let value = value.split(['#', ';']).next().unwrap_or("").trim().trim_matches('"');
            if value.is_empty() {
                continue;
            }
            let path = tilde(value, home);
            let path = if path.is_absolute() { path } else { config.parent().map(|d| d.join(&path)).unwrap_or(path) };
            if include && matches!(crate::permissions::classify_path(&path, workdir, cfg, false), crate::permissions::Effect::Refused | crate::permissions::Effect::SensitiveRead) {
                continue;
            }
            if !out.contains(&path) {
                out.push(path);
            }
        }
    }
    out
}

/// The temporary folder shell commands get as `TMPDIR`: their own, so the sockets they make there
/// work while other programs' sockets in the user's temporary folder stay out of reach.
pub fn shell_tmpdir() -> PathBuf {
    // On macOS the user's temporary folder is too long for a socket address, so Python's
    // multiprocessing would fall back to `/tmp`, where other programs' sockets are. A short folder
    // of the user's own keeps those sockets in reach of the command and nothing else.
    #[cfg(target_os = "macos")]
    {
        use std::os::unix::fs::{MetadataExt, PermissionsExt};
        let uid = unsafe { libc::getuid() };
        let dir = PathBuf::from(format!("/private/tmp/heron-{uid}"));
        let _ = std::fs::create_dir(&dir);
        if let Ok(meta) = std::fs::symlink_metadata(&dir) {
            if meta.is_dir() && meta.uid() == uid && std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700)).is_ok() {
                return dir;
            }
        }
    }
    let dir = std::env::temp_dir().join("heron-shell");
    let _ = std::fs::create_dir_all(&dir);
    dunce::canonicalize(&dir).unwrap_or(dir)
}

/// Local sockets act with the owner's keys without any key file being read (ssh-agent, gpg-agent,
/// Docker, tmux, password managers). A command may reach only name lookup, the system log, and
/// sockets in the working folder or its own temporary folder (Python's multiprocessing puts its
/// own there too: see `shell_tmpdir`). Never `/tmp/pymp-*`: other programs' multiprocessing servers
/// listen there and run what they are sent.
fn local_sockets(workdir: &Path) -> String {
    let own: String = [workdir.to_path_buf(), shell_tmpdir()].iter().map(|d| format!(" (remote unix-socket (subpath {}))", sbpl_quote(d))).collect();
    format!(
        "(deny network-outbound (remote unix-socket))\n(allow network-outbound (remote unix-socket (path-literal \"/private/var/run/mDNSResponder\")) (remote unix-socket (path-literal \"/private/var/run/syslog\")){own})\n"
    )
}

/// May an MCP grant name this path? Absolute, not too broad, not a secret, not Refused, and not
/// inside Heron's home. A working folder that merely contains Heron's home stays open: the home is
/// denied again after the grant, which is what closes it.
pub(crate) fn mcp_grant_open(cfg: &Config, path: &Path) -> bool {
    if !path.is_absolute()
        || crate::permissions::too_broad(path)
        || crate::permissions::is_secret_path(path)
    {
        return false;
    }
    if crate::permissions::ReadRoots::of(cfg)
        .refused(path)
        .is_some()
    {
        return false;
    }
    !crate::permissions::heron_homes(cfg)
        .iter()
        .any(|home| path.starts_with(home))
}

/// Paths bubblewrap hides from an MCP server: the shell's secret set, every Heron home that exists,
/// and every Refused path that exists. Heron's home is hidden even when the working folder sits
/// inside it (`hidden` would otherwise keep that folder visible).
/// `/var` and `/private/var` are the same folder on macOS, and so are `/tmp` and `/private/tmp`.
/// A rule that names only the canonical spelling misses the path a process still has.
fn symlink_alias(path: &Path) -> Option<PathBuf> {
    let text = path.to_string_lossy();
    let swap = |from: &str, to: &str| -> Option<String> {
        if text == from {
            Some(to.to_string())
        } else {
            text.strip_prefix(&format!("{from}/")).map(|rest| format!("{to}/{rest}"))
        }
    };
    let mapped = swap("/private/var", "/var").or_else(|| swap("/var", "/private/var")).or_else(|| swap("/private/tmp", "/tmp")).or_else(|| swap("/tmp", "/private/tmp"))?;
    Some(PathBuf::from(mapped))
}

fn database_roots(workdir: &Path) -> Vec<PathBuf> {
    let mut roots = vec![workdir.to_path_buf()];
    if let Some(alias) = symlink_alias(workdir) {
        if !roots.contains(&alias) {
            roots.push(alias);
        }
    }
    roots
}

fn path_is_backup(path: &Path) -> bool {
    path.components().any(|component| component.as_os_str() == "backups")
}

/// Directories whose own `heron.db` and `db.key` a jailed server may open: its working folder, and
/// a home it was explicitly given. Refused folders, Heron's homes, secrets, and `backups` are left out.
pub(crate) fn mcp_database_dirs(cfg: &Config, workdir: &Path, extra: &[PathBuf]) -> Vec<PathBuf> {
    let mut dirs = Vec::new();
    for path in std::iter::once(workdir.to_path_buf()).chain(extra.iter().cloned()) {
        if path_is_backup(&path) || !mcp_grant_open(cfg, &path) || dirs.iter().any(|have| have == &path) {
            continue;
        }
        dirs.push(path);
    }
    dirs
}

/// Read and write rules for `heron.db` (and its WAL sidecars) and `db.key` sitting directly in
/// `dirs`. Not any descendant of those directories.
fn own_database(dirs: &[PathBuf]) -> String {
    let mut rule = String::from("(allow file-read* file-write*");
    for dir in dirs {
        for root in database_roots(dir) {
            let escaped = seatbelt_regex(&crate::protect::regex_escape(&root.to_string_lossy()));
            rule.push_str(&format!(
                r#" (regex #"^{escaped}/heron\.db(-wal|-shm)?$") (regex #"^{escaped}/db\.key$")"#
            ));
        }
    }
    rule.push_str(")\n");
    rule
}

/// Last-match deny for every database copy the allow above must not reopen: nested paths and backups.
fn reclose_database_copies(workdir: &Path) -> String {
    let mut rule = String::from("(deny file-read* file-write*");
    for root in database_roots(workdir) {
        let escaped = seatbelt_regex(&crate::protect::regex_escape(&root.to_string_lossy()));
        rule.push_str(&format!(
            r#" (regex #"^{escaped}/.+/heron\.db(-wal|-shm)?$") (regex #"^{escaped}/.+/db\.key$") (regex #"^{escaped}/backups(/.*)?$")"#
        ));
    }
    rule.push_str(")\n");
    rule
}

fn mach_rule(action: &str, names: &[&str]) -> String {
    let body: String = names.iter().map(|name| format!(" (global-name \"{name}\")")).collect();
    format!("({action} mach-lookup{body})\n")
}

fn push_alias(out: &mut Vec<PathBuf>, path: PathBuf) {
    if !out.contains(&path) {
        out.push(path.clone());
    }
    if let Some(alias) = symlink_alias(&path) {
        if !out.contains(&alias) {
            out.push(alias);
        }
    }
}

fn mcp_concealed(cfg: &Config, home: &Path, workdir: &Path) -> Vec<PathBuf> {
    let mut v = hidden(cfg, home, workdir);
    let push = |v: &mut Vec<PathBuf>, path: &Path| {
        if !path.exists() {
            return;
        }
        let path = dunce::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        if !v.contains(&path) {
            v.push(path);
        }
    };
    for path in crate::permissions::heron_homes(cfg) {
        push(&mut v, &path);
    }
    for path in crate::permissions::ReadRoots::of(cfg).refused_paths() {
        push(&mut v, path);
    }
    v
}

/// The Seatbelt profile for one stdio MCP server. Same last-match order as [`seatbelt_profile`]: deny
/// reads under the user roots and Heron's homes, allow metadata, allow the executable's folder, the
/// working folder and the declared paths, deny every write, allow the working folder, temporary
/// folders and the declared write paths, then deny Refused paths and secrets again. Heron's homes are
/// denied once more after the CA bundles, so a declared path cannot reopen them. The network stays
/// open unless `egress` says otherwise. Launching anything outside the sandbox is last.
#[allow(clippy::too_many_arguments)]
pub fn seatbelt_mcp_profile(
    cfg: &Config,
    home: &Path,
    workdir: &Path,
    command_dir: &Path,
    read: &[PathBuf],
    write: &[PathBuf],
    egress: Option<&EgressRules>,
    database_dirs: &[PathBuf],
) -> String {
    let roots = crate::permissions::ReadRoots::of(cfg);
    let mut deny_roots = Vec::new();
    for path in [home.to_path_buf(), PathBuf::from("/Users"), PathBuf::from("/Volumes")].into_iter().chain(crate::permissions::heron_homes(cfg)) {
        push_alias(&mut deny_roots, path);
    }
    let mut p = String::from("(version 1)\n(allow default)\n");
    p.push_str(&format!("(deny file-read*{})\n", subpaths(&deny_roots)));
    p.push_str("(allow file-read-metadata)\n");
    let mut readable = Vec::new();
    for path in [workdir, command_dir] {
        if mcp_grant_open(cfg, path) {
            push_alias(&mut readable, path.to_path_buf());
        }
    }
    for path in read {
        if mcp_grant_open(cfg, path) {
            push_alias(&mut readable, path.clone());
        }
    }
    if !readable.is_empty() {
        p.push_str(&format!("(allow file-read*{})\n", subpaths(&readable)));
    }
    p.push_str("(deny file-write*)\n");
    let mut writable = Vec::new();
    for path in [PathBuf::from("/private/tmp"), PathBuf::from("/private/var/folders"), PathBuf::from("/dev"), shell_tmpdir()] {
        push_alias(&mut writable, path);
    }
    if mcp_grant_open(cfg, workdir) {
        push_alias(&mut writable, workdir.to_path_buf());
    }
    for path in write {
        if mcp_grant_open(cfg, path) {
            push_alias(&mut writable, path.clone());
        }
    }
    p.push_str(&format!("(allow file-write*{})\n", subpaths(&writable)));
    if !roots.refused_paths().is_empty() {
        p.push_str(&format!(
            "(deny file-read* file-write*{})\n",
            subpaths(roots.refused_paths())
        ));
        let ancestors = refused_ancestors(roots.refused_paths(), &writable);
        if !ancestors.is_empty() {
            p.push_str(&format!("(deny file-write*{})\n", literals(&ancestors)));
        }
    }
    let regexes = |patterns: &[&str]| -> String {
        patterns
            .iter()
            .map(|r| format!(" (regex #\"{}\")", seatbelt_regex(r)))
            .collect()
    };
    p.push_str(&format!(
        "(deny file-read*{})\n(deny file-write*{}{})\n",
        regexes(SEATBELT_SECRET_PATTERNS),
        regexes(SEATBELT_SECRET_PATTERNS),
        regexes(SEATBELT_SECRET_FOLDERS)
    ));
    // Those secret rules close every `heron.db` and `*.key`. Reopen only the database files that
    // sit directly in the working folder or in a home this server was given. Nested copies,
    // `backups`, and Refused paths are denied first and again afterwards, so the allow is not the
    // last match for them. Heron's homes are denied once more below.
    let db_dirs = mcp_database_dirs(cfg, workdir, database_dirs);
    if !db_dirs.is_empty() {
        p.push_str(&reclose_database_copies(workdir));
        p.push_str(&own_database(&db_dirs));
    }
    if !roots.refused_paths().is_empty() {
        p.push_str(&format!(
            "(deny file-read* file-write*{})\n",
            subpaths(roots.refused_paths())
        ));
    }
    p.push_str(&ca_bundles());
    let mut homes = Vec::new();
    for path in crate::permissions::heron_homes(cfg) {
        push_alias(&mut homes, path);
    }
    p.push_str(&format!(
        "(deny file-read* file-write*{})\n",
        subpaths(&homes)
    ));
    // Trust evaluation stays allowed (it does not return secrets). Keychain item lookups,
    // including the security agent, are denied so `git credential-osxkeychain` cannot read an
    // item and so startup does not wait on an agent prompt that never arrives.
    p.push_str(&mach_rule("allow", TRUST_SERVICES));
    p.push_str(&mach_rule("deny", MCP_KEYCHAIN_SERVICES));
    p.push_str(&local_sockets(workdir));
    if let Some(egress) = egress {
        p.push_str(&crate::egress::seatbelt_rules(&egress.deny_ports, home));
    }
    p.push_str(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n"));
    p
}

/// The Seatbelt profile for one command or CLI. Seatbelt applies the last rule that matches, so the
/// order is the design: deny reads under the user roots, allow metadata everywhere, allow the readable
/// set, deny writes except the writable set, deny protected paths inside it (shell only), then deny
/// Refused paths and secrets again (writes too, so nothing is renamed out of its rule), reopen the
/// public CA bundles for reading, the socket and network rules, and last, launching anything outside
/// the sandbox. An MCP server uses [`seatbelt_mcp_profile`], which adds a last deny of Heron's homes.
pub fn seatbelt_profile(cfg: &Config, home: &Path, workdir: &Path, profile: &Profile) -> String {
    if let Profile::Mcp { command_dir, read, write, egress, database_dirs } = profile {
        return seatbelt_mcp_profile(cfg, home, workdir, command_dir, read, write, egress.as_ref(), database_dirs);
    }
    let roots = crate::permissions::ReadRoots::of(cfg);
    let mut p = String::from("(version 1)\n(allow default)\n");
    p.push_str(&format!("(deny file-read*{})\n", subpaths(&[home.to_path_buf(), PathBuf::from("/Users"), PathBuf::from("/Volumes"), cfg.home.clone()])));
    // Path resolution, `realpath` and git need to `stat` parent folders. This shows that a file exists,
    // its size and its time, never its contents.
    p.push_str("(allow file-read-metadata)\n");
    let regexes = |patterns: &[&str]| -> String { patterns.iter().map(|r| format!(" (regex #\"{}\")", seatbelt_regex(r))).collect() };
    let secrets = || format!("(deny file-read*{})\n(deny file-write*{}{})\n", regexes(SEATBELT_SECRET_PATTERNS), regexes(SEATBELT_SECRET_PATTERNS), regexes(SEATBELT_SECRET_FOLDERS));
    let ancestors = |refused: &[PathBuf], writable: &[PathBuf]| {
        let a = refused_ancestors(refused, writable);
        if a.is_empty() { String::new() } else { format!("(deny file-write*{})\n", literals(&a)) }
    };
    let launch = format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n");
    match profile {
        Profile::Shell { grants, protect, egress, toolchain } => {
            let folders = cfg.work_folders(workdir);
            let mut readable = vec![workdir.to_path_buf()];
            readable.extend(folders.iter().cloned());
            readable.extend(grants.iter().filter_map(|g| match g {
                ReadGrant::Folder(f) => Some(f.clone()),
                ReadGrant::Exact(_) => None,
            }));
            readable.extend(TOOLCHAIN_DIRS.iter().map(|d| home.join(d)));
            let mut single = vec![home.join(".gitconfig")];
            single.extend(git_config_files(cfg, home, workdir));
            // A `read=:` grant opens that one path, never anything under it, even when it names a
            // folder (`read=:/`).
            single.extend(grants.iter().filter_map(|g| match g {
                ReadGrant::Exact(e) => Some(e.clone()),
                ReadGrant::Folder(_) => None,
            }));
            p.push_str(&format!("(allow file-read*{}{})\n", subpaths(&readable), literals(&single)));
            p.push_str("(deny file-write*)\n");
            let mut writable = vec![PathBuf::from("/private/tmp"), PathBuf::from("/private/var/folders"), PathBuf::from("/dev"), workdir.to_path_buf()];
            writable.extend(writable_extras(home));
            writable.extend(folders.iter().cloned());
            p.push_str(&format!("(allow file-write*{})\n", subpaths(&writable)));
            let mut protected = vec![];
            for folder in std::iter::once(workdir).chain(folders.iter().map(PathBuf::as_path)) {
                let (protect_rules, paths) = crate::protect::seatbelt_rules(folder, home, &crate::permissions::heron_homes(cfg), protect, &writable);
                p.push_str(&protect_rules);
                protected.extend(paths.into_iter().filter(|p| !protected.contains(p)).collect::<Vec<_>>());
            }
            p.push_str(&format!("(deny file-read* file-write*{})\n", subpaths(roots.refused_paths())));
            p.push_str(&ancestors(roots.refused_paths(), &writable));
            p.push_str(&secrets());
            p.push_str(&ancestors(&protected, &writable));
            p.push_str(&ca_bundles());
            let names: Vec<String> = KEYCHAIN_SERVICES.iter().map(|n| format!(" (global-name \"{n}\")")).collect();
            p.push_str(&format!("(deny mach-lookup{})\n", names.concat()));
            p.push_str(&local_sockets(workdir));
            if let Some(egress) = egress {
                p.push_str(&crate::egress::seatbelt_rules(&egress.deny_ports, home));
            }
            p.push_str(&crate::toolchain::seatbelt_denies(toolchain, home));
            p.push_str(&launch);
        }
        Profile::Cli { spec, binary_dir, extra_read } => {
            let canonical = |d: &PathBuf| dunce::canonicalize(d).unwrap_or_else(|_| d.clone());
            let mut readable = vec![workdir.to_path_buf(), canonical(binary_dir)];
            readable.extend(extra_read.iter().map(canonical));
            p.push_str(&format!("(allow file-read*{})\n", subpaths(&readable)));
            p.push_str("(deny file-write*)\n");
            let writable = [PathBuf::from("/dev"), workdir.to_path_buf()];
            p.push_str(&format!("(allow file-write*{})\n", subpaths(&writable)));
            let own = own_config_dirs(cfg, spec, home);
            let own_forms: Vec<PathBuf> = own.iter().flat_map(|d| both_forms(d)).collect();
            let refused: Vec<PathBuf> = roots.refused_paths().iter().filter(|r| !own_forms.iter().any(|o| r.starts_with(o))).cloned().collect();
            if !refused.is_empty() {
                p.push_str(&format!("(deny file-read* file-write*{})\n", subpaths(&refused)));
                p.push_str(&ancestors(&refused, &writable));
            }
            p.push_str(&secrets());
            // Only a CLI that keeps its login in the Keychain reaches the Keychain folder. No CLI's
            // securityd lookups are denied: they also load the system root certificates.
            if spec.credential_store == CredentialStore::MacosKeychain {
                p.push_str(&format!("(allow file-read* file-write*{})\n", subpaths(&[home.join("Library/Keychains")])));
            }
            // After the Refused and secret rules, so they win over them: a CLI's own folders are the
            // one exception to Refused, and only inside its own sandbox. A CLI with no folders of its
            // own (custom-cli) gets no rule: a bare `(allow file-read* file-write*)` would open
            // everything.
            if !own.is_empty() {
                p.push_str(&format!("(allow file-read* file-write*{})\n", subpaths(&own)));
            }
            p.push_str(&launch);
        }
        Profile::Mcp { .. } => unreachable!("an MCP profile is built by seatbelt_mcp_profile"),
    }
    p
}

/// The command prefix that runs a program inside the sandbox, or None when there is none. `workdir` is
/// the working folder for the shell and an MCP server, and the run folder for a CLI. The caller
/// appends the program and its arguments. A CLI is wrapped only by Seatbelt: on Linux and Windows it
/// runs as before. An MCP server is wrapped by Seatbelt and by bubblewrap.
pub fn wrap(cfg: &Config, workdir: &Path, profile: &Profile) -> Option<(String, Vec<String>)> {
    let home = dirs::home_dir().unwrap_or_else(|| PathBuf::from("/"));
    let home = dunce::canonicalize(&home).unwrap_or(home);
    #[cfg(test)]
    let home = crate::toolchain::TEST_HOME.try_with(|h| h.clone()).unwrap_or(home);
    let s = |p: &Path| p.to_string_lossy().to_string();
    match (active(cfg), profile) {
        (Kind::None, _) | (Kind::Bubblewrap, Profile::Cli { .. }) => None,
        (Kind::Bubblewrap, Profile::Shell { protect, .. }) => {
            let mut a = bwrap_base();
            let folders = cfg.work_folders(workdir);
            for dir in writable_extras(&home).iter().chain(&folders).chain([&workdir.to_path_buf()]) {
                a.extend(["--bind".to_string(), s(dir), s(dir)]);
            }
            let concealed = mcp_concealed(cfg, &home, workdir);
            cover(&mut a, &concealed);
            // A working folder inside a covered one (Heron's own home) is opened again.
            if concealed.iter().any(|p| workdir.starts_with(p)) {
                a.extend(["--bind".to_string(), s(workdir), s(workdir)]);
            }
            hold_repositories(&mut a, workdir, &protect.repos);
            for folder in &folders {
                hold_repositories(&mut a, folder, &protect.repos);
            }
            let blank = unreadable_file(cfg);
            for path in crate::protect::secrets_to_hide(&protect.secrets, &protect.repos) {
                a.extend(["--ro-bind".to_string(), s(&blank), s(&path)]);
            }
            a.extend(["--chdir".to_string(), s(workdir), "--".to_string()]);
            Some((s(&probed().program), a))
        }
        (Kind::Bubblewrap, Profile::Mcp { command_dir, read, write, .. }) => {
            let mut a = bwrap_base();
            // The executable and declared reads first, then the writable folders, so one declared for
            // both stays writable, then the concealed paths
            // so a grant cannot reopen Heron's home, a Refused path or a secret directory.
            let bind = |a: &mut Vec<String>, flag: &str, dir: &Path| {
                if mcp_grant_open(cfg, dir) && dir.exists() {
                    a.extend([flag.to_string(), s(dir), s(dir)]);
                }
            };
            bind(&mut a, "--ro-bind", command_dir);
            for dir in read {
                bind(&mut a, "--ro-bind", dir);
            }
            bind(&mut a, "--bind", workdir);
            for dir in write {
                bind(&mut a, "--bind", dir);
            }
            cover(&mut a, &mcp_concealed(cfg, &home, workdir));
            a.extend(["--chdir".to_string(), s(workdir), "--".to_string()]);
            Some((s(&probed().program), a))
        }
        (Kind::Seatbelt, profile) => Some((s(&probed().program), vec!["-p".to_string(), seatbelt_profile(cfg, &home, workdir, profile)])),
    }
}

/// What a shell command may read besides the working folder: the folders of the standing `read:`
/// rules (in the settings file and those saved from approvals) and, while the conversation is not
/// tainted, the `read:` folders and `read=:` single paths of this conversation. Once outside content is
/// present a conversation grant no longer applies, as it no longer applies to a read. A grant made
/// earlier in the same turn that is not saved yet is not seen, so the command fails closed.
pub fn shell_grants(cfg: &Config, store: &crate::store::Store, session_id: &str, tainted: bool) -> Vec<ReadGrant> {
    read_grants(cfg, store, (!tainted).then_some(session_id))
}

/// One thing the user granted for reading.
#[derive(Debug, Clone, PartialEq)]
pub enum ReadGrant {
    /// A `read:` folder rule: the folder and everything under it.
    Folder(PathBuf),
    /// A `read=:` grant: that one path, never anything under it.
    Exact(PathBuf),
}

impl ReadGrant {
    pub fn path(&self) -> &Path {
        match self {
            ReadGrant::Folder(p) | ReadGrant::Exact(p) => p,
        }
    }
}

/// What the user granted for reading: the standing `read:` rules, plus the `read:` and `read=:` grants
/// of one conversation when `session_id` is given. Too-broad folders and relative paths are left out.
pub fn read_grants(cfg: &Config, store: &crate::store::Store, session_id: Option<&str>) -> Vec<ReadGrant> {
    read_grants_from(standing_rules(cfg, store), store, session_id)
}

/// The standing rules: those in the settings, and the saved "always" answers as they are now.
pub fn standing_rules(cfg: &Config, store: &crate::store::Store) -> Vec<String> {
    let mut rules: Vec<String> = cfg.permissions.allow.clone();
    if let Some(saved) = store.kv_get("allow_rules") {
        rules.extend(serde_json::from_str::<Vec<String>>(&saved).unwrap_or_default());
    }
    rules
}

/// [`read_grants`], with the standing rules given.
pub fn read_grants_from(standing: Vec<String>, store: &crate::store::Store, session_id: Option<&str>) -> Vec<ReadGrant> {
    let mut rules = standing;
    if let Some(saved) = session_id.and_then(|s| store.kv_get(&format!("grants:{s}"))) {
        rules.extend(serde_json::from_str::<Vec<String>>(&saved).unwrap_or_default());
    }
    let mut out: Vec<ReadGrant> = vec![];
    for rule in rules {
        let grant = if let Some(file) = rule.strip_prefix("read=:") {
            Some(ReadGrant::Exact(PathBuf::from(file)))
        } else {
            crate::permissions::read_rule_folder(&rule).filter(|f| !crate::permissions::too_broad(f)).map(ReadGrant::Folder)
        };
        if let Some(grant) = grant.filter(|g| g.path().is_absolute()) {
            if !out.contains(&grant) {
                out.push(grant);
            }
        }
    }
    out
}

/// A Seatbelt test that cannot run here: it prints `<why>; skipping`, or panics when
/// `HERON_REQUIRE_SEATBELT=1`, so a skipped Seatbelt test cannot pass in the gate.
#[cfg(test)]
pub(crate) fn skip_seatbelt_test(why: &str) {
    if std::env::var("HERON_REQUIRE_SEATBELT").as_deref() == Ok("1") {
        panic!("HERON_REQUIRE_SEATBELT=1, but {why}");
    }
    eprintln!("{why}; skipping");
}

/// Shown to the model when a command was refused in a way Heron's own rules explain. `folders` are the
/// owner's folders it could not read.
pub fn blocked_hint(folders: &[PathBuf]) -> String {
    let mut text = if folders.is_empty() {
        String::from(
            "[Heron's own protection may have stopped part of this, so what it printed may be incomplete. Commands read only the working folder and system folders, and change files only in the working folder. \
             To read another folder of the user's, run the command again with it in `read_folders`. ",
        )
    } else {
        let names: Vec<String> = folders.iter().map(|f| serde_json::to_string(&f.to_string_lossy()).unwrap_or_default()).collect();
        format!(
            "[Heron's own protection stopped this, not the operating system or a system setting, so what it printed is wrong or incomplete. \
             If it only reads there, run the same command again now with \"read_folders\": [{}]: the user is asked, and the work goes on after their yes. That opens nothing for writing. ",
            names.join(", ")
        )
    };
    text.push_str("One file is simpler with read_file. To write a file outside the working folder, use write_file. Both ask the user when they must. Secrets, browser profiles (.mozilla, Chrome, Chromium, Brave, Edge), keyrings and Heron's own data stay closed. Don't send the user to System Settings, and don't talk to them about shells, sandboxes or tools: say that you need their permission for the folder.]");
    text
}

pub fn looks_denied(output: &str) -> bool {
    ["Read-only file system", "Operation not permitted", "Permission denied"].iter().any(|m| output.contains(m))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What `sh -c script` prints inside bubblewrap in `ws`, or None where there is none.
    #[cfg(target_os = "linux")]
    fn in_bubblewrap(cfg: &Config, ws: &Path, script: &str) -> Option<String> {
        if available() != Kind::Bubblewrap {
            eprintln!("no bubblewrap here; skipping");
            return None;
        }
        let (program, args) = wrap(cfg, ws, &Profile::Shell { grants: vec![], protect: crate::protect::scan(ws), egress: None, toolchain: Default::default() }).unwrap();
        let mut cmd = std::process::Command::new(program);
        cmd.args(args).args(["/bin/sh", "-c", script]).env("XDG_RUNTIME_DIR", "/run/user/1").env("GIT_CONFIG_GLOBAL", "/dev/null");
        let out = cmd.output().unwrap();
        Some(format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr)))
    }

    #[cfg(target_os = "linux")]
    fn linux_bench() -> (tempfile::TempDir, Config, PathBuf) {
        let dir = tempfile::tempdir_in(concat!(env!("CARGO_MANIFEST_DIR"), "/target")).unwrap();
        let root = dunce::canonicalize(dir.path()).unwrap();
        let ws = root.join("ws");
        std::fs::create_dir_all(&ws).unwrap();
        (dir, Config { home: root.join("heron"), ..Default::default() }, ws)
    }

    #[test]
    #[cfg(target_os = "linux")]
    fn a_linux_command_sees_no_login_secret_or_socket() {
        let (dir, mut cfg, ws) = linux_bench();
        let login = dir.path().join("claude");
        std::fs::create_dir_all(&login).unwrap();
        std::fs::write(login.join(".credentials.json"), "LOGIN").unwrap();
        std::fs::write(ws.join(".env"), "SECRET").unwrap();
        std::fs::write(ws.join("notes.txt"), "NOTES").unwrap();
        cfg.llm.cli_config_dir = login.display().to_string();
        let script = format!("cat {}/.credentials.json .env notes.txt; echo x > new; cat new; echo \"[$XDG_RUNTIME_DIR]\"; ls /run/user", login.display());
        let Some(said) = in_bubblewrap(&cfg, &ws, &script) else { return };
        assert!(!said.contains("LOGIN") && !said.contains("SECRET"), "{said}");
        assert!(said.contains("NOTES\nx\n[]\n") || said.contains("NOTESx\n[]\n"), "{said}");
        assert_eq!(std::fs::read_to_string(ws.join(".env")).unwrap(), "SECRET");

        // A working folder inside Heron's own folder stays open, and the rest of it closed.
        let inside = cfg.home.join("workspace");
        std::fs::create_dir_all(&inside).unwrap();
        std::fs::write(cfg.home.join("db.key.txt"), "KEY").unwrap();
        let said = in_bubblewrap(&cfg, &inside, "echo made > file; cat file ../db.key.txt").unwrap();
        assert!(said.starts_with("made\n") && !said.contains("KEY"), "{said}");
        assert_eq!(std::fs::read_to_string(inside.join("file")).unwrap(), "made\n");
    }

    #[test]
    fn seatbelt_secret_patterns_match_the_secret_check() {
        let compiled: Vec<regex::Regex> = SEATBELT_SECRET_PATTERNS.iter().map(|r| regex::Regex::new(&seatbelt_regex(r)).unwrap()).collect();
        let seatbelt = |p: &str| compiled.iter().any(|r| r.is_match(p));
        let cases = [
            "/Users/u/.ssh/id_rsa", "/Users/u/.ssh", "/Users/u/.SSH/config", "/Users/u/.aws/credentials", "/Users/u/.gnupg/x", "/Users/u/.kube/config", "/Users/u/.docker/config.json",
            "/Users/u/.config/gcloud/a", "/Users/u/p/.env", "/Users/u/p/.env.local", "/Users/u/p/.ENV", "/Users/u/p/.envrc", "/Users/u/p/.environment", "/Users/u/id_ed25519.pub", "/Users/u/id_ecdsa",
            "/Users/u/.netrc", "/Users/u/.npmrc", "/Users/u/.pypirc", "/Users/u/.git-credentials", "/Users/u/x/credentials", "/Users/u/x/credentials.json", "/Users/u/x/server.pem", "/Users/u/x/server.KEY",
            "/Users/u/Downloads/AuthKey_ABC.p8", "/Users/u/x/id.P12", "/Users/u/x/id.pfx", "/Users/u/.heron-signing", "/Users/u/.heron-signing/keychain.password", "/Users/u/Documents/heron-signing/heron-signing.password",
            "/Users/u/p/my.p12.txt", "/Users/u/p/heron-signing.md", "/Users/u/p/map8",
            "/Users/u/.heron/heron.db", "/Users/u/.heron/heron.db-wal", "/Users/u/.heron/secrets.json", "/Users/u/.config/gh/hosts.yml", "/Users/u/.config/git/credentials", "/Users/u/.cargo/credentials.toml",
            "/Users/u/.bash_history", "/Users/u/.zsh_history", "/Users/u/.python_history", "/Users/u/.lesshst", "/Users/u/.zsh_sessions/abc.history", "/Users/u/.local/share/fish/fish_history",
            "/Users/u/Library/Application Support/Google/Chrome/Default/Login Data", "/Users/u/Library/x/Cookies", "/Users/u/Library/x/Web Data-journal",
            "/Users/u/Downloads/Chrome Passwords.csv", "/Users/u/Downloads/passwords.csv", "/Users/u/Downloads/logins.csv", "/Users/u/Downloads/x.1PUX", "/Users/u/Downloads/bitwarden_export_20261224.json", "/Users/u/Downloads/Proton Pass_export.csv",
            "/Users/u/p/password_reset.rs", "/Users/u/p/data.csv", "/Users/u/p/keepass.md",
            "/Users/u/p/notes.md", "/Users/u/p/src/main.rs", "/Users/u/p/keys.txt", "/Users/u/p/monkey", "/Users/u/p/history.md", "/Users/u/.cargo/config.toml", "/Users/u/p/.github/workflows/ci.yml",
            "/Users/u/p/environment.ts", "/Users/u/p/.envy/x", "/opt/homebrew/bin/git", "/Users/u/p/my.pem.txt", "/Users/u/p/sshd/x",
        ];
        for path in cases {
            assert_eq!(seatbelt(path), crate::permissions::is_secret_path(Path::new(path)), "{path}");
        }
        // The two left out on purpose.
        assert!(crate::permissions::is_secret_path(Path::new("/etc/shadow")) && !seatbelt("/etc/shadow"));
        assert!(!seatbelt("/dev/null") && !seatbelt("/dev/urandom"));
    }

    /// SBPL text with every quoted string removed (honouring `\\` and `\"` escapes), so what is left
    /// is the rules themselves.
    fn sbpl_outside_strings(text: &str) -> String {
        let (mut out, mut chars, mut quoted) = (String::new(), text.chars(), false);
        while let Some(c) = chars.next() {
            match (quoted, c) {
                (true, '\\') => {
                    chars.next();
                }
                (_, '"') => quoted = !quoted,
                (false, c) => out.push(c),
                (true, _) => {}
            }
        }
        out
    }

    #[test]
    fn a_quote_in_the_working_folder_cannot_add_rules_to_the_socket_deny() {
        let workdir = Path::new("/tmp/w\") (allow default) (x \"");
        let text = local_sockets(workdir);
        assert!(text.contains(&sbpl_quote(workdir)), "{text}");
        assert!(!sbpl_outside_strings(&text).contains("allow default"), "the folder name became a rule:\n{text}");
        assert!(sbpl_outside_strings(&format!("(subpath \"{}\")", workdir.display())).contains("allow default"), "the check sees an injection");
    }

    #[test]
    fn seatbelt_regex_is_case_insensitive_outside_brackets() {
        assert_eq!(seatbelt_regex(r"^.*/\.env$"), r"^.*/\.[eE][nN][vV]$");
        assert_eq!(seatbelt_regex(r"[-a-z0-9_.]+"), r"[-a-zA-Z0-9_.]+");
        assert_eq!(seatbelt_regex(r"[^/]"), r"[^/]");
    }

    fn cli_spec(id: &str) -> CliSpec {
        crate::cli_llm::spec_for(id).unwrap()
    }

    #[test]
    fn git_config_files_are_the_excludes_attributes_and_include_paths() {
        let home = tempfile::tempdir().unwrap();
        let h = home.path();
        // `/srv/attrs` has no drive on Windows, so a git config there names it with one.
        let attrs = if cfg!(windows) { "C:/srv/attrs" } else { "/srv/attrs" };
        std::fs::write(
            h.join(".gitconfig"),
            format!("[user]\n\tname = x\n[core]\n\texcludesfile = ~/.gitignore_global\n\tattributesFile = \"{attrs}\" # comment\n\teditor = vim\n[include]\n\tpath = extra.inc\n[includeIf \"gitdir:~/work/\"]\n\tpath = ~/.gitconfig-work\n[credential]\n\thelper = osxkeychain\n"),
        )
        .unwrap();
        let cfg = Config { home: h.join(".heron-test-home"), ..Default::default() };
        let ws = h.join("project");
        assert_eq!(git_config_files(&cfg, h, &ws), vec![h.join(".gitignore_global"), PathBuf::from(attrs), h.join("extra.inc"), h.join(".gitconfig-work")]);
        assert!(git_config_files(&cfg, &h.join("nowhere"), &ws).is_empty());
        // An include that names a secret or a Refused file is not opened.
        let real = real_home();
        std::fs::write(
            h.join(".gitconfig"),
            format!("[include]\n\tpath = ~/.ssh/config\n\tpath = {}/.claude/settings.json\n\tpath = {}/hosts.inc\n\tpath = plain.inc\n", real.display(), cfg.home.display()),
        )
        .unwrap();
        assert_eq!(git_config_files(&cfg, h, &ws), vec![h.join("plain.inc")]);
    }

    /// The real home folder: the Refused list is built from it.
    fn real_home() -> PathBuf {
        let h = dirs::home_dir().unwrap();
        dunce::canonicalize(&h).unwrap_or(h)
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn shell_profile_has_the_designed_order() {
        let home = real_home();
        let h = home.display().to_string();
        let cfg = Config { home: home.join(".heron-profile-test"), ..Default::default() };
        let profile = seatbelt_profile(&cfg, &home, &home.join("project-profile-test"), &Profile::Shell { grants: vec![ReadGrant::Folder(home.join("Documents/notes-profile-test"))], protect: Default::default(), egress: None, toolchain: Default::default() });
        let at = |needle: &str| profile.find(needle).unwrap_or_else(|| panic!("{needle} missing from:\n{profile}"));
        let deny_roots = at(&format!("(deny file-read* (subpath \"{h}\") (subpath \"/Users\") (subpath \"/Volumes\") (subpath \"{h}/.heron-profile-test\") (subpath \"/System/Volumes/Data{h}\") (subpath \"/System/Volumes/Data/Users\") (subpath \"/System/Volumes/Data/Volumes\")"));
        let metadata = at("(allow file-read-metadata)");
        let readable = at(&format!("(allow file-read* (subpath \"{h}/project-profile-test\") (subpath \"{h}/Documents/notes-profile-test\") (subpath \"{h}/.config/git\")"));
        assert!(profile[readable..].contains(&format!("(literal \"{h}/.gitconfig\")")));
        let deny_write = at("(deny file-write*)");
        let write = at(&format!("(allow file-write* (subpath \"/private/tmp\") (subpath \"/private/var/folders\") (subpath \"/dev\") (subpath \"{h}/project-profile-test\")"));
        let refused = at(&format!("(deny file-read* file-write* (subpath \"{h}/.heron-profile-test\")"));
        let secrets = at("(deny file-read* (regex #\"");
        let secret_writes = secrets + profile[secrets..].find("(deny file-write* (regex #\"").expect("secret writes");
        let keychain = at("(deny mach-lookup (global-name \"com.apple.SecurityServer\")");
        let launch = at(LAUNCH_SERVICES);
        assert!(
            deny_roots < metadata && metadata < readable && readable < deny_write && deny_write < write && write < refused && refused < secrets && secrets < secret_writes && secret_writes < keychain && keychain < launch,
            "{profile}"
        );
        assert!(profile.ends_with(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n")), "the launch rules come last: {profile}");
        assert!(profile[refused..secrets].contains(&format!("{h}/.claude\"")) && profile[refused..secrets].contains(&format!("{h}/Library/Keychains\"")), "every Refused path is denied: {profile}");
        // ...by its firmlink alias too (`/System/Volumes/Data/Users/<me>/.claude` is `~/.claude`).
        for refused_alias in [format!("(subpath \"/System/Volumes/Data{h}/.claude\")"), format!("(subpath \"/System/Volumes/Data{h}/.heron-profile-test\")")] {
            assert!(profile[refused..secrets].contains(&refused_alias), "{refused_alias} missing from the Refused block: {profile}");
        }
        assert!(profile.starts_with("(version 1)\n(allow default)\n"));
    }

    #[test]
    fn data_volume_alias_goes_both_ways() {
        assert_eq!(data_volume_alias(Path::new("/Users/me/.codex")), Some(PathBuf::from("/System/Volumes/Data/Users/me/.codex")));
        assert_eq!(data_volume_alias(Path::new("/System/Volumes/Data/Users/me/.codex")), Some(PathBuf::from("/Users/me/.codex")));
        assert_eq!(data_volume_alias(Path::new("/")), None);
        assert_eq!(data_volume_alias(Path::new("relative/path")), None);
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn cli_profile_is_narrower_and_opens_only_its_own_config() {
        let home = real_home();
        let h = home.display().to_string();
        let cfg = Config { home: home.join(".heron-profile-test"), ..Default::default() };
        let run = PathBuf::from("/private/var/folders/xy/T/heron-cli-1");
        let codex = cli_spec("codex-cli");
        let profile = seatbelt_profile(&cfg, &home, &run, &Profile::Cli { spec: &codex, binary_dir: PathBuf::from("/opt/homebrew/lib/node_modules/@openai/codex"), extra_read: vec![] });
        let at = |needle: &str| profile.find(needle).unwrap_or_else(|| panic!("{needle} missing from:\n{profile}"));
        at("(allow file-read* (subpath \"/private/var/folders/xy/T/heron-cli-1\") (subpath \"/opt/homebrew/lib/node_modules/@openai/codex\") (subpath \"/System/Volumes/Data/private/var/folders/xy/T/heron-cli-1\")");
        let write = at("(allow file-write* (subpath \"/dev\") (subpath \"/private/var/folders/xy/T/heron-cli-1\") (subpath \"/System/Volumes/Data/dev\")");
        let refused = at(&format!("(deny file-read* file-write* (subpath \"{h}/.heron-profile-test\")"));
        let secrets = at("(deny file-read* (regex #\"");
        let secret_writes = secrets + profile[secrets..].find("(deny file-write* (regex #\"").expect("secret writes");
        let own = at(&format!("(allow file-read* file-write* (subpath \"{h}/.codex\")"));
        let launch = at(LAUNCH_SERVICES);
        assert!(write < refused && refused < secrets && secrets < secret_writes && secret_writes < own && own < launch, "{profile}");
        assert!(profile.ends_with(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n")), "the launch rules come last: {profile}");
        // A CLI that keeps its login in its own folder: no Keychain folder, and no securityd deny.
        assert!(!profile.lines().any(|l| l.starts_with("(allow") && l.contains("Library/Keychains")), "{profile}");
        for name in KEYCHAIN_SERVICES {
            assert!(!profile.contains(name), "{name} denied to a CLI:\n{profile}");
        }
        // Its own folder is not in the Refused block; another CLI's is.
        assert!(!profile[refused..secrets].contains(&format!("{h}/.codex\"")) && profile[refused..secrets].contains(&format!("{h}/.claude\"")), "{profile}");
        // No grants, toolchain folders, .gitconfig or shared temp folders.
        for absent in [".gitconfig", "/private/tmp\"", "/.cargo", "/.rustup"] {
            assert!(!profile.contains(absent), "{absent} in:\n{profile}");
        }
        // A Keychain CLI gets the Keychain folder, and no securityd deny either.
        let claude = cli_spec("claude-cli");
        let profile = seatbelt_profile(&cfg, &home, &run, &Profile::Cli { spec: &claude, binary_dir: home.join(".local/share/claude/versions"), extra_read: vec![] });
        for name in KEYCHAIN_SERVICES {
            assert!(!profile.contains(name), "{name} denied to a CLI:\n{profile}");
        }
        let keychain = profile.find(&format!("(allow file-read* file-write* (subpath \"{h}/Library/Keychains\")")).expect("keychain allow");
        let own = profile.find(&format!("(allow file-read* file-write* (subpath \"{h}/.claude\") (subpath \"{h}/.claude.json\")")).expect("own config");
        assert!(profile.find("(deny file-read* file-write*").unwrap() < keychain && keychain < own, "{profile}");
        assert!(profile.ends_with(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n")), "{profile}");
    }

    /// Every allow or deny in a profile names at least one path: Seatbelt reads a rule with no filter
    /// as "everything", so an empty list must drop the rule, never leave it bare.
    fn no_bare_file_rules(profile: &str) {
        for line in profile.lines() {
            let bare = ["(allow file-read*)", "(allow file-write*)", "(allow file-read* file-write*)", "(deny file-read* file-write*)"];
            assert!(!bare.contains(&line.trim()), "bare rule `{line}` in:\n{profile}");
        }
    }

    #[test]
    fn a_cli_with_no_config_folders_gets_no_open_rule() {
        let home = real_home();
        let cfg = Config { home: home.join(".heron-profile-test"), ..Default::default() };
        let custom = cli_spec("custom-cli");
        assert!(own_config_dirs(&cfg, &custom, &home).is_empty(), "custom-cli has no folders of its own");
        let profile = seatbelt_profile(&cfg, &home, Path::new("/private/var/folders/xy/T/heron-cli-2"), &Profile::Cli { spec: &custom, binary_dir: PathBuf::from("/usr/local/bin"), extra_read: vec![] });
        no_bare_file_rules(&profile);
        // The last file rule is still a deny: nothing after the secrets reopens the home folder.
        let last_allow = profile.rfind("(allow file-").unwrap();
        assert!(last_allow < profile.find("(deny file-read* (regex #\"").unwrap(), "{profile}");
        // The other profiles have no bare rule either.
        for id in ["claude-cli", "codex-cli", "gemini-cli", "opencode-cli"] {
            let spec = cli_spec(id);
            no_bare_file_rules(&seatbelt_profile(&cfg, &home, Path::new("/tmp/run"), &Profile::Cli { spec: &spec, binary_dir: PathBuf::from("/usr/local/bin"), extra_read: vec![] }));
        }
        no_bare_file_rules(&seatbelt_profile(&cfg, &home, Path::new("/tmp/ws"), &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() }));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn shell_profile_refuses_every_registry_config_folder() {
        // The text half of `every_registry_config_dir_is_refused_in_the_sandbox`, which runs only
        // under Seatbelt: every CLI's config folder is in the Refused block, present on disk or not.
        let home = real_home();
        let cfg = Config { home: home.join(".heron-profile-test"), ..Default::default() };
        let profile = seatbelt_profile(&cfg, &home, &home.join("project-profile-test"), &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        let refused = &profile[profile.find("(deny file-read* file-write*").unwrap()..profile.find("(deny file-read* (regex #\"").unwrap()];
        for spec in crate::cli_llm::providers() {
            for d in spec.config_dirs {
                let path = tilde(d, &home);
                assert!(refused.contains(&format!("(subpath {})", sbpl_quote(&path))), "{} ({}) missing from the Refused block:\n{refused}", path.display(), spec.id);
            }
        }
    }

    #[test]
    fn a_cli_is_wrapped_only_by_seatbelt() {
        let cfg = Config { agent: crate::config::AgentConfig { sandbox: "off".into(), ..Default::default() }, ..Default::default() };
        let spec = cli_spec("codex-cli");
        assert!(wrap(&cfg, Path::new("/tmp"), &Profile::Cli { spec: &spec, binary_dir: PathBuf::from("/usr/bin"), extra_read: vec![] }).is_none());
        assert!(wrap(&cfg, Path::new("/tmp"), &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() }).is_none());
        let on = Config::default();
        let wrapped = wrap(&on, Path::new("/tmp"), &Profile::Cli { spec: &spec, binary_dir: PathBuf::from("/usr/bin"), extra_read: vec![] });
        match available() {
            Kind::Seatbelt => assert_eq!(wrapped.unwrap().0, "/usr/bin/sandbox-exec"),
            Kind::Bubblewrap | Kind::None => assert!(wrapped.is_none(), "a CLI is never wrapped by bubblewrap"),
        }
        assert_eq!(required(), cfg!(target_os = "macos"));
    }

    /// A `sandbox-exec` earlier on `PATH` is never the one that runs: the wrapper is named by absolute path.
    #[test]
    #[cfg(target_os = "macos")]
    fn a_sandbox_exec_earlier_on_path_is_not_used() {
        // `active`, as `wrap` uses: with the sandbox switched off there is nothing to wrap.
        if active(&Config::default()) != Kind::Seatbelt {
            return skip_seatbelt_test(&format!("Seatbelt is not in effect here ({})", active(&Config::default()).name()));
        }
        let dir = tempfile::tempdir().unwrap();
        let marker = dir.path().join("fake-ran");
        let fake = dir.path().join("sandbox-exec");
        std::fs::write(&fake, format!("#!/bin/sh\ntouch '{}'\nexit 0\n", marker.display())).unwrap();
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        let spec = cli_spec("codex-cli");
        let (program, prefix) = wrap(&Config::default(), dir.path(), &Profile::Cli { spec: &spec, binary_dir: PathBuf::from("/usr/bin"), extra_read: vec![] }).unwrap();
        // The child's own PATH puts the fake first, as a hostile or careless PATH would. Only the child's
        // environment is set: changing this process's PATH would race other tests that spawn children.
        let status = std::process::Command::new(&program)
            .args(&prefix)
            .arg("/usr/bin/true")
            .env_clear()
            .env("PATH", format!("{}:/usr/bin:/bin", dir.path().display()))
            .current_dir(dir.path())
            .status()
            .unwrap();
        assert!(!marker.exists(), "the fake sandbox-exec on PATH ran instead of {SANDBOX_EXEC}");
        assert!(status.success(), "the real sandbox-exec ran /usr/bin/true: {status}");
    }

    #[test]
    #[cfg(unix)]
    fn a_sandbox_program_is_trusted_only_when_no_one_else_can_replace_it() {
        use std::os::unix::fs::{symlink, PermissionsExt};
        let me = unsafe { libc::geteuid() };
        let mine_or_root = |uid: u32| uid == 0 || uid == me;
        let chmod = |p: &Path, mode: u32| std::fs::set_permissions(p, std::fs::Permissions::from_mode(mode)).unwrap();
        // The system temporary folder is writable by everyone on Linux, so the fixture lives in target/.
        let target = Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
        std::fs::create_dir_all(&target).unwrap();
        let dir = tempfile::tempdir_in(&target).unwrap();
        let bin = dir.path().join("bwrap");
        std::fs::write(&bin, "#!/bin/sh\n").unwrap();
        chmod(&bin, 0o755);
        let real = std::fs::canonicalize(&bin).unwrap();
        assert_eq!(trusted_program(&bin, mine_or_root), Some(real.clone()), "a file only its owner can change is trusted");
        assert_eq!(trusted_program(&bin, |uid| uid == 0), None, "a file the user owns is not root's");
        let link = dir.path().join("link");
        symlink(&bin, &link).unwrap();
        assert_eq!(trusted_program(&link, mine_or_root), Some(real.clone()), "a link is judged by its target");
        chmod(&bin, 0o757);
        assert_eq!(trusted_program(&bin, mine_or_root), None, "other users can write the file");
        chmod(&bin, 0o775);
        assert_eq!(trusted_program(&bin, mine_or_root), None, "the group can write the file");
        chmod(&bin, 0o644);
        assert_eq!(trusted_program(&bin, mine_or_root), None, "the file is not executable");
        chmod(&bin, 0o755);
        chmod(dir.path(), 0o777);
        assert_eq!(trusted_program(&bin, mine_or_root), None, "other users can replace the file through its folder");
        chmod(dir.path(), 0o700);
        assert_eq!(trusted_program(dir.path(), mine_or_root), None, "a folder is not a program");
        assert_eq!(trusted_program(&dir.path().join("missing"), mine_or_root), None);
        assert!(BWRAP_CANDIDATES.iter().all(|c| Path::new(c).is_absolute()));
    }

    #[test]
    #[cfg(unix)]
    fn wrap_runs_the_program_the_probe_checked() {
        let wrapped = wrap(&Config::default(), Path::new("/tmp"), &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        match available() {
            Kind::None => assert!(wrapped.is_none()),
            kind => {
                let program = wrapped.expect("a sandbox is available").0;
                assert_eq!(Path::new(&program), probed().program.as_path());
                if kind == Kind::Bubblewrap {
                    let trusted: Vec<PathBuf> = BWRAP_CANDIDATES.iter().filter_map(|c| trusted_program(Path::new(c), |uid| uid == 0)).collect();
                    assert!(trusted.contains(&PathBuf::from(&program)), "{program} is not a trusted bubblewrap ({trusted:?})");
                } else {
                    assert_eq!(program, "/usr/bin/sandbox-exec");
                }
            }
        }
    }

    #[test]
    #[cfg(target_os = "macos")]
    fn a_sandbox_exec_earlier_on_the_childs_path_never_runs() {
        use std::os::unix::fs::PermissionsExt;
        let cfg = Config::default();
        if active(&cfg) != Kind::Seatbelt {
            return skip_seatbelt_test(&format!("Seatbelt is not in effect here ({})", active(&cfg).name()));
        }
        let fake_dir = tempfile::tempdir().unwrap();
        let ran = fake_dir.path().join("fake-ran");
        let fake = fake_dir.path().join("sandbox-exec");
        std::fs::write(&fake, format!("#!/bin/sh\ntouch '{}'\necho fake\n", ran.display())).unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o755)).unwrap();
        let ws = tempfile::tempdir().unwrap();
        let ws = dunce::canonicalize(ws.path()).unwrap();
        let (program, prefix) = wrap(&cfg, &ws, &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() }).expect("Seatbelt wraps a shell command");
        // The callers clear the environment and hand the child an allowlisted PATH, and the program
        // is looked up on that PATH.
        let out = std::process::Command::new(&program)
            .args(&prefix)
            .args(["/bin/echo", "real"])
            .current_dir(&ws)
            .env_clear()
            .env("PATH", format!("{}:/usr/bin:/bin", fake_dir.path().display()))
            .output()
            .unwrap();
        assert!(!ran.exists(), "the sandbox-exec on PATH ran instead of the system one (program {program:?})");
        assert_eq!(String::from_utf8_lossy(&out.stdout), "real\n", "{out:?}");
    }

    #[test]
    fn shell_grants_come_from_standing_rules_and_this_conversation() {
        let store = crate::store::Store::in_memory().unwrap();
        // A grant must be an absolute path, and `/srv/x` has no drive on Windows, so a Windows fixture
        // names one.
        let abs = |p: &str| if cfg!(windows) { format!("C:{p}") } else { p.to_string() };
        let mut cfg = Config::default();
        cfg.permissions.allow = vec![format!("read:{}/**", abs("/srv/docs")), "shell:git *".into(), "read:/**".into()];
        store.kv_set("allow_rules", &serde_json::to_string(&[format!("read:{}/**", abs("/srv/saved"))]).unwrap()).unwrap();
        store.kv_set("grants:s1", &serde_json::to_string(&[format!("read:{}/**", abs("/srv/talk")), format!("read=:{}", abs("/srv/one/file.txt")), "write_file:*".to_string()]).unwrap()).unwrap();
        store.kv_set("grants:s2", &serde_json::to_string(&[format!("read:{}/**", abs("/srv/other"))]).unwrap()).unwrap();
        let grants = shell_grants(&cfg, &store, "s1", false);
        assert_eq!(
            grants,
            vec![
                ReadGrant::Folder(PathBuf::from(abs("/srv/docs"))),
                ReadGrant::Folder(PathBuf::from(abs("/srv/saved"))),
                ReadGrant::Folder(PathBuf::from(abs("/srv/talk"))),
                ReadGrant::Exact(PathBuf::from(abs("/srv/one/file.txt"))),
            ],
            "a too-broad rule and another conversation's grant are left out"
        );
    }

    #[test]
    fn own_config_dirs_take_the_configured_folder_only_for_its_provider_and_never_a_broad_one() {
        let home = real_home();
        let codex = cli_spec("codex-cli");
        let acct = home.join("heron-own-dirs-test/acct");
        let mut cfg = Config { home: home.join(".heron-profile-test"), ..Default::default() };
        cfg.llm.cli_config_dir = acct.display().to_string();
        cfg.llm.provider = "claude-cli".into();
        assert!(!own_config_dirs(&cfg, &codex, &home).contains(&acct), "claude-cli's account folder is not codex-cli's");
        assert!(own_config_dirs(&cfg, &cli_spec("claude-cli"), &home).contains(&acct));
        cfg.llm.provider = "codex-cli".into();
        assert!(own_config_dirs(&cfg, &codex, &home).contains(&acct));
        // `/Users` is the folder a macOS home folder sits in. On Windows it has no drive, so it becomes
        // a folder of the current drive, which is not the profile's parent: `home.parent()` is that case.
        let mut broad_folders = vec!["~", "/", home.parent().unwrap().to_str().unwrap()];
        if !cfg!(windows) {
            broad_folders.push("/Users");
        }
        for broad in broad_folders {
            cfg.llm.cli_config_dir = broad.into();
            let normalized = PathBuf::from(crate::cli_llm::normalize_config_dir(broad));
            assert!(!own_config_dirs(&cfg, &codex, &home).contains(&normalized), "{broad} must not become a CLI's own folder");
            let profile = seatbelt_profile(&cfg, &home, Path::new("/private/var/folders/xy/T/heron-cli-3"), &Profile::Cli { spec: &codex, binary_dir: PathBuf::from("/usr/local/bin"), extra_read: vec![] });
            let opened = profile.lines().find(|l| l.starts_with("(allow file-read* file-write*")).unwrap();
            assert!(!opened.contains(&format!("(subpath {})", sbpl_quote(&normalized))), "{broad}: {opened}");
        }
    }

    #[test]
    #[cfg_attr(not(unix), ignore = "the toolchain check runs only on unix")]
    fn changed_toolchain_is_denied_in_the_profile() {
        let home = PathBuf::from("/Users/someone");
        let ws = home.join("project-toolchain-test");
        let cfg = Config { home: home.join(".heron"), ..Default::default() };
        let changed = crate::toolchain::ToolchainState::Changed { toolchains: vec!["stable-aarch64-apple-darwin".into()], files: vec![], since: 1, during: None };
        let shell = |toolchain| seatbelt_profile(&cfg, &home, &ws, &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain });
        let profile = shell(changed);
        let deny = format!("(deny file-read* (subpath {})", sbpl_quote(&home.join(".rustup/toolchains/stable-aarch64-apple-darwin")));
        let at = profile.find(&deny).unwrap_or_else(|| panic!("no toolchain deny in:\n{profile}"));
        let allow = profile.find(&format!("(subpath {})", sbpl_quote(&home.join(".rustup")))).unwrap();
        assert!(allow < at, "the deny must come after the toolchain folders are opened");
        assert!(at < profile.find(JOB_CREATION).unwrap(), "the deny comes before the launch rules");
        assert!(!shell(crate::toolchain::ToolchainState::Trusted).contains(".rustup/toolchains/stable"));
        assert!(!shell(crate::toolchain::ToolchainState::NoBaseline).contains(".rustup/toolchains/stable"));
    }

    #[test]
    fn cli_profile_has_no_egress_rules() {
        let home = PathBuf::from("/Users/someone");
        let cfg = Config { home: home.join(".heron"), ..Default::default() };
        let codex = cli_spec("codex-cli");
        let cli = seatbelt_profile(&cfg, &home, Path::new("/private/var/folders/xy/T/heron-cli-4"), &Profile::Cli { spec: &codex, binary_dir: PathBuf::from("/usr/local/bin"), extra_read: vec![] });
        assert!(!cli.contains("network-outbound") && !cli.contains("remote ip"), "{cli}");
        assert!(!cli.contains(".rustup/toolchains/"), "{cli}");
        let shell = seatbelt_profile(&cfg, &home, &home.join("p"), &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        assert!(!shell.contains("(remote ip"), "egress None leaves the shell's network open: {shell}");
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn secrets_and_refused_ancestors_are_write_denied_in_both_profiles() {
        // The text half of `secrets_and_refused_paths_cannot_be_renamed_out_of_their_rules`.
        let home = real_home();
        let ws = home.join("project-rename-test");
        let mut cfg = Config { home: ws.join("data/heron"), ..Default::default() };
        cfg.llm.cli_config_dir = ws.join("a/b/acct").display().to_string();
        let shell = seatbelt_profile(&cfg, &home, &ws, &Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        let run = ws.clone();
        let codex = cli_spec("codex-cli");
        let cli = seatbelt_profile(&cfg, &home, &run, &Profile::Cli { spec: &codex, binary_dir: PathBuf::from("/usr/local/bin"), extra_read: vec![] });
        let w = ws.display().to_string();
        for profile in [&shell, &cli] {
            let line = |start: &str, has: &str| profile.lines().find(|l| l.starts_with(start) && l.contains(has)).unwrap_or_else(|| panic!("{start} with {has} missing from:\n{profile}")).to_string();
            let secret_writes = line("(deny file-write* (regex #\"", &seatbelt_regex(SEATBELT_SECRET_PATTERNS[0]));
            for pattern in SEATBELT_SECRET_PATTERNS.iter().chain(SEATBELT_SECRET_FOLDERS) {
                assert!(secret_writes.contains(&format!("(regex #\"{}\")", seatbelt_regex(pattern))), "{pattern} is not write-denied: {secret_writes}");
            }
            let ancestors = line("(deny file-write* (literal", &format!("(literal \"{w}/a/b\")"));
            for a in [format!("{w}/a/b"), format!("{w}/a"), w.clone(), format!("{w}/data")] {
                assert!(ancestors.contains(&format!("(literal \"{a}\")")), "{a} can be renamed: {ancestors}");
            }
            // Only ancestors: never the Refused folder's contents, nor the home folder above the writable one.
            assert!(!ancestors.contains(&format!("(literal \"{w}/a/b/acct\")")) && !ancestors.contains(&format!("(literal \"{}\")", home.display())), "{ancestors}");
        }
        let compiled: Vec<regex::Regex> = SEATBELT_SECRET_FOLDERS.iter().map(|r| regex::Regex::new(&seatbelt_regex(r)).unwrap()).collect();
        let folder = |p: &str| compiled.iter().any(|r| r.is_match(p));
        for p in ["/u/p/.config", "/u/p/.CONFIG/gh", "/u/p/.config/git", "/u/p/.config/gcloud", "/u/.heron", "/u/.local", "/u/.local/share", "/u/.local/share/fish"] {
            assert!(folder(p), "{p}");
        }
        for p in ["/u/p/.config/new.txt", "/u/p/.config/gh/new.txt", "/u/p/.configs", "/u/p/x.config", "/u/.local/bin"] {
            assert!(!folder(p), "{p}: new files inside the folders stay writable");
        }
    }

    fn shell_with(cfg: &Config, home: &Path, ws: &Path, protect: crate::protect::Scan, egress: Option<EgressRules>) -> String {
        seatbelt_profile(cfg, home, ws, &Profile::Shell { grants: vec![], protect, egress, toolchain: Default::default() })
    }

    #[cfg(unix)]
    #[test]
    fn shell_profile_denies_protected_writes_after_the_writable_allowance() {
        let dir = tempfile::tempdir().unwrap();
        let ws = dunce::canonicalize(dir.path()).unwrap().join("project");
        std::fs::create_dir_all(ws.join("app/.git/hooks")).unwrap();
        std::fs::write(ws.join("app/.git/config"), "[core]\n").unwrap();
        let home = PathBuf::from("/Users/someone");
        let cfg = Config { home: home.join(".heron"), ..Default::default() };
        let scan = crate::protect::scan(&ws);
        assert_eq!(scan.repos.len(), 1);
        let profile = shell_with(&cfg, &home, &ws, scan, None);
        let at = |needle: &str| profile.find(needle).unwrap_or_else(|| panic!("{needle} missing from:\n{profile}"));
        let w = ws.display().to_string();
        let write = at(&format!("(allow file-write* (subpath \"/private/tmp\") (subpath \"/private/var/folders\") (subpath \"/dev\") (subpath \"{w}\")"));
        let names = at(&format!(" (regex #\"{}\")", seatbelt_regex(&format!("^{}/(.*/)?\\.envrc$", crate::protect::regex_escape(&w)))));
        let hooks = at(&seatbelt_regex(r"(.*/)?\.git/(.*/)?hooks/.+$"));
        let samples = at(&seatbelt_regex(r"(.*/)?\.git/(.*/)?hooks/[^/]+\.sample$"));
        let config = at(&format!("(literal \"{w}/app/.git/config\")"));
        let refused = at("(deny file-read* file-write* (subpath");
        let secrets = at("(deny file-read* (regex #\"");
        let after_secrets = &profile[secrets..];
        let repo_ancestors = secrets + after_secrets.find(&format!("(literal \"{w}/app\")")).unwrap_or_else(|| panic!("no rename deny over the repository:\n{profile}"));
        let launch = at(JOB_CREATION);
        assert!(write < names && names < hooks && hooks < samples && samples < config && config < refused && refused < secrets && secrets < repo_ancestors && repo_ancestors < launch, "{profile}");
        let line_of = |i: usize| profile[..i].rfind('\n').map_or(0, |n| n + 1);
        assert!(profile[line_of(repo_ancestors)..].starts_with("(deny file-write* (literal"), "{profile}");
        assert!(profile[line_of(samples)..].starts_with("(allow file-write*"), "only git's samples are allowed back: {profile}");
        let no_repo = shell_with(&cfg, &home, &ws, Default::default(), None);
        assert!(!no_repo.contains(&format!("(literal \"{w}/app/.git/config\")")), "the config literal comes from the scan: {no_repo}");
    }

    #[test]
    fn egress_off_leaves_network_rules_out() {
        let home = PathBuf::from("/Users/someone");
        let ws = home.join("project-egress-test");
        let cfg = Config { home: home.join(".heron"), ..Default::default() };
        let open = shell_with(&cfg, &home, &ws, Default::default(), None);
        for rule in ["(remote ip", "/private/var/run/mDNSResponder\")))", ".orbstack"] {
            assert!(!open.contains(rule), "{rule} with egress off:\n{open}");
        }
        assert!(open.contains("(allow network-outbound (remote unix-socket (path-literal \"/private/var/run/mDNSResponder\"))"), "#79's socket rules stay: {open}");
        let filtered = shell_with(&cfg, &home, &ws, Default::default(), Some(EgressRules { deny_ports: vec![7878, 9000] }));
        for rule in [
            "(deny network-outbound (remote ip \"*:*\"))",
            "(allow network-outbound (remote ip \"localhost:*\"))",
            "(deny network-outbound (remote ip \"localhost:7878\"))",
            "(deny network-outbound (remote ip \"localhost:9000\"))",
            "(deny network-outbound (remote unix-socket (path-literal \"/private/var/run/mDNSResponder\")))",
        ] {
            assert!(filtered.contains(rule), "{rule} missing:\n{filtered}");
        }
    }

    #[test]
    fn egress_rules_come_after_local_socket_rules() {
        let home = PathBuf::from("/Users/someone");
        let cfg = Config { home: home.join(".heron"), ..Default::default() };
        let profile = shell_with(&cfg, &home, &home.join("project-egress-test"), Default::default(), Some(EgressRules { deny_ports: vec![7878] }));
        let at = |needle: &str| profile.find(needle).unwrap_or_else(|| panic!("{needle} missing from:\n{profile}"));
        let own_sockets = at("(deny network-outbound (remote unix-socket))\n");
        let resolver_allowed = at("(allow network-outbound (remote unix-socket (path-literal \"/private/var/run/mDNSResponder\"))");
        let ip_deny = at("(deny network-outbound (remote ip \"*:*\"))");
        let loopback = at("(allow network-outbound (remote ip \"localhost:*\"))");
        let api_port = at("(deny network-outbound (remote ip \"localhost:7878\"))");
        let resolver_denied = at("(deny network-outbound (remote unix-socket (path-literal \"/private/var/run/mDNSResponder\")))");
        let docker = at("(deny network-outbound (remote unix-socket (subpath \"/var/run/docker.sock\")))");
        let launch = at(JOB_CREATION);
        assert!(own_sockets < resolver_allowed && resolver_allowed < ip_deny && ip_deny < loopback && loopback < api_port && api_port < resolver_denied && resolver_denied < docker && docker < launch, "{profile}");
        assert!(profile.ends_with(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n")), "{profile}");
    }

    /// A path that is absolute on every platform the tests run on.
    fn abs(path: &str) -> PathBuf {
        if cfg!(windows) {
            PathBuf::from(format!("C:{path}"))
        } else {
            PathBuf::from(path)
        }
    }

    fn mcp_profile(read: Vec<PathBuf>, write: Vec<PathBuf>) -> String {
        let home = abs("/Users/someone");
        let cfg = Config {
            home: abs("/Users/someone/.heron"),
            ..Default::default()
        };
        seatbelt_mcp_profile(
            &cfg,
            &home,
            &abs("/Users/someone/project"),
            &abs("/usr/bin"),
            &read,
            &write,
            None,
            &[],
        )
    }

    #[test]
    fn mcp_profile_closes_heron_home_secrets_and_refused_paths_after_the_grants() {
        let home = abs("/Users/someone");
        let heron = abs("/Users/someone/.heron");
        let project = abs("/Users/someone/project");
        let notes = abs("/Users/someone/Documents/notes");
        let bin = abs("/usr/bin");
        let cfg = Config {
            home: heron.clone(),
            ..Default::default()
        };
        // A declared grant of Heron's home, of a key folder and of a secret file must not be opened.
        let profile = seatbelt_mcp_profile(
            &cfg,
            &home,
            &project,
            &bin,
            &[
                notes.clone(),
                heron.clone(),
                abs("/Users/someone/.ssh"),
                abs("/Users/someone/id_rsa"),
            ],
            &[notes.clone(), heron.clone()],
            None,
            &[],
        );
        no_bare_file_rules(&profile);
        let at = |needle: &str| {
            profile
                .find(needle)
                .unwrap_or_else(|| panic!("{needle} missing from:\n{profile}"))
        };
        let deny_roots = at("(deny file-read*");
        let metadata = at("(allow file-read-metadata)");
        let grant = at("(allow file-read* (subpath");
        let deny_write = at("(deny file-write*)");
        let allow_write = at("(allow file-write*");
        let secrets = at("(deny file-read* (regex #\"");
        let homes = profile.rfind("(deny file-read* file-write*").unwrap();
        let launch = at(JOB_CREATION);
        assert!(
            deny_roots < metadata
                && metadata < grant
                && grant < deny_write
                && deny_write < allow_write
                && allow_write < secrets
                && secrets < homes
                && homes < launch,
            "{profile}"
        );
        assert!(
            profile.ends_with(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n")),
            "{profile}"
        );
        let norm = |text: &str| text.replace('\\', "/");
        let grant_line = norm(profile[grant..].lines().next().unwrap());
        let write_line = norm(profile[allow_write..].lines().next().unwrap());
        let shows = |line: &str, path: &Path| line.contains(&norm(&path.to_string_lossy()));
        for opened in [&project, &notes, &bin] {
            assert!(
                shows(&grant_line, opened),
                "{} was not granted:\n{grant_line}",
                opened.display()
            );
        }
        assert!(
            shows(&write_line, &notes),
            "a declared folder is not writable:\n{write_line}"
        );
        for closed in [
            &heron,
            &abs("/Users/someone/.ssh"),
            &abs("/Users/someone/id_rsa"),
        ] {
            assert!(
                !shows(&grant_line, closed),
                "{} was granted:\n{grant_line}",
                closed.display()
            );
            assert!(
                !shows(&write_line, closed),
                "{} is writable:\n{write_line}",
                closed.display()
            );
        }
        assert!(
            shows(&norm(&profile[homes..launch]), &heron),
            "Heron's home is not denied again after the grants:\n{profile}"
        );
        assert!(
            profile.contains(&seatbelt_regex(SEATBELT_SECRET_PATTERNS[0])),
            "secret patterns missing:\n{profile}"
        );
        // The same profile, reached through the shared entry, is the one a spawn uses.
        let via = seatbelt_profile(
            &cfg,
            &home,
            &project,
            &Profile::Mcp {
                command_dir: bin,
                read: vec![notes.clone()],
                write: vec![notes],
                egress: None,
                database_dirs: vec![],
            },
        );
        assert!(via.contains("(deny file-read* (regex #\"") && shows(&norm(&via), &heron));
        let dropped = mcp_profile(vec![heron.clone()], vec![]);
        let dropped_grant = dropped
            .lines()
            .find(|l| l.starts_with("(allow file-read* (subpath"))
            .unwrap();
        assert!(
            !shows(&norm(dropped_grant), &heron),
            "granting Heron's home opened it:\n{dropped_grant}"
        );
    }

    #[test]
    fn mcp_profile_denies_securityd_and_keeps_trust_evaluation() {
        let profile = mcp_profile(vec![], vec![]);
        let trust = profile.find("(allow mach-lookup").expect("trustd stays allowed so startup does not wait");
        let deny = profile.find("(deny mach-lookup (global-name \"com.apple.SecurityServer\")").expect("keychain deny");
        assert!(trust < deny, "the non-secret trust lookup is allowed and the keychain deny is the later match:\n{profile}");
        let deny_line = profile[deny..].lines().next().unwrap();
        for name in MCP_KEYCHAIN_SERVICES {
            assert!(deny_line.contains(&format!("(global-name \"{name}\")")), "{name} missing from {deny_line}");
        }
        for name in TRUST_SERVICES {
            assert!(!deny_line.contains(name), "trust service {name} was denied:\n{deny_line}");
            assert!(profile[..deny].contains(name), "{name} is not allowed before the keychain deny:\n{profile}");
        }
        assert!(profile.ends_with(&format!("{JOB_CREATION}\n{LAUNCH_SERVICES}\n")), "{profile}");
    }

    #[test]
    fn mcp_database_allow_does_not_reopen_nested_refused_or_backup_copies() {
        let home = abs("/Users/someone");
        let project = abs("/Users/someone/project");
        let server_home = abs("/Users/someone/project/server-home");
        let cfg = Config { home: abs("/Users/someone/.heron"), ..Default::default() };
        let profile = seatbelt_mcp_profile(&cfg, &home, &project, &abs("/usr/bin"), &[], &[], None, std::slice::from_ref(&server_home));
        let root = seatbelt_regex(&crate::protect::regex_escape(&project.to_string_lossy()));
        let home_root = seatbelt_regex(&crate::protect::regex_escape(&server_home.to_string_lossy()));
        let reclose_at = profile.find("(deny file-read* file-write* (regex").expect("nested database deny");
        let reclose_line = profile[reclose_at..].lines().next().unwrap();
        assert!(reclose_line.contains(&format!(r#"^{root}/.+/heron\.db(-wal|-shm)?$"#)), "{reclose_line}");
        assert!(reclose_line.contains(&format!(r#"^{root}/.+/db\.key$"#)), "{reclose_line}");
        assert!(reclose_line.contains(&format!(r#"^{root}/backups(/.*)?$"#)), "{reclose_line}");
        let allow_at = reclose_at + profile[reclose_at..].find("(allow file-read* file-write* (regex").expect("exact database allow");
        let allow_line = profile[allow_at..].lines().next().unwrap();
        assert!(!allow_line.contains("(/.*)?"), "the database allow matches any descendant:\n{allow_line}");
        assert!(allow_line.contains(&format!(r#"^{root}/heron\.db(-wal|-shm)?$"#)), "{allow_line}");
        assert!(allow_line.contains(&format!(r#"^{home_root}/heron\.db(-wal|-shm)?$"#)), "the server's own home database stays open:\n{allow_line}");
        assert!(allow_line.contains(&format!(r#"^{home_root}/db\.key$"#)), "{allow_line}");
        assert!(!allow_line.contains("backups"), "a backup copy was reopened:\n{allow_line}");
        let refused_again = profile[allow_at..].find("(deny file-read* file-write* (subpath").expect("refused paths are denied again after the database allow");
        assert!(reclose_at < allow_at && allow_at < allow_at + refused_again, "Refused paths are denied after the exact database allow:\n{profile}");
        let secrets = profile.find("(deny file-read* (regex #\"").unwrap();
        assert!(secrets < reclose_at, "secret denies still come before the database rules:\n{profile}");
        let backup_home = abs("/Users/someone/project/backups");
        let closed = seatbelt_mcp_profile(&cfg, &home, &project, &abs("/usr/bin"), &[], &[], None, &[backup_home]);
        let closed_allow = closed[closed.find("(allow file-read* file-write* (regex").unwrap()..].lines().next().unwrap();
        assert!(!closed_allow.contains("backups"), "a backups directory was accepted as a database home:\n{closed_allow}");
    }

    #[test]
    fn an_mcp_server_is_wrapped_by_seatbelt_and_bubblewrap() {
        let cfg = Config {
            agent: crate::config::AgentConfig {
                sandbox: "off".into(),
                ..Default::default()
            },
            ..Default::default()
        };
        let profile = Profile::Mcp {
            command_dir: PathBuf::from("/usr/bin"),
            read: vec![],
            write: vec![],
            egress: None,
            database_dirs: vec![],
        };
        assert!(wrap(&cfg, Path::new("/tmp"), &profile).is_none());
        let on = Config::default();
        let wrapped = wrap(&on, Path::new("/tmp"), &profile);
        match available() {
            Kind::Seatbelt => assert_eq!(wrapped.unwrap().0, "/usr/bin/sandbox-exec"),
            Kind::Bubblewrap => {
                let (program, args) = wrapped.expect("bubblewrap wraps an MCP server");
                assert!(program.ends_with("bwrap"), "{program}");
                assert!(args.iter().any(|a| a == "--die-with-parent"));
                assert!(args.iter().any(|a| a == "--"));
            }
            Kind::None => assert!(wrapped.is_none()),
        }
    }

    /// Run `cat` on one file inside an MCP profile and return both streams.
    #[cfg(unix)]
    fn mcp_cat(prefix: &(String, Vec<String>), cat: &Path, file: &Path, workdir: &Path) -> String {
        let out = std::process::Command::new(&prefix.0)
            .args(&prefix.1)
            .arg(cat)
            .arg(file)
            .current_dir(workdir)
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .output()
            .unwrap();
        format!(
            "{}{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        )
    }

    #[cfg(unix)]
    #[test]
    fn an_mcp_child_cannot_read_heron_home_or_a_private_key() {
        if active(&Config::default()) == Kind::None {
            return skip_seatbelt_test(&format!(
                "no MCP sandbox here ({})",
                active(&Config::default()).name()
            ));
        }
        let cat = ["/bin/cat", "/usr/bin/cat"]
            .iter()
            .map(PathBuf::from)
            .find(|p| p.is_file());
        let Some(cat) = cat else {
            return skip_seatbelt_test("no cat binary, so the MCP jail cannot be driven");
        };
        let sh = ["/bin/sh", "/usr/bin/sh"]
            .iter()
            .copied()
            .find(|p| Path::new(p).is_file())
            .unwrap_or("/bin/sh");
        let root = tempfile::tempdir().unwrap();
        let root = dunce::canonicalize(root.path()).unwrap();
        let heron_home = root.join("heron-home");
        let ws = root.join("ws");
        let allowed = root.join("allowed");
        std::fs::create_dir_all(&heron_home).unwrap();
        std::fs::create_dir_all(&ws).unwrap();
        std::fs::create_dir_all(allowed.join("nested")).unwrap();
        std::fs::write(heron_home.join("notes.txt"), "HERON-HOME-SENTINEL").unwrap();
        std::fs::write(ws.join("ok.txt"), "WORKSPACE-SENTINEL").unwrap();
        std::fs::write(allowed.join("data.txt"), "DECLARED-SENTINEL").unwrap();
        let key = root.join("keys/.ssh/id_rsa");
        std::fs::create_dir_all(key.parent().unwrap()).unwrap();
        std::fs::write(&key, "PRIVATE-KEY-SENTINEL").unwrap();
        let cfg = Config {
            home: heron_home.clone(),
            ..Default::default()
        };
        let profile = Profile::Mcp {
            command_dir: cat.parent().unwrap().to_path_buf(),
            read: vec![allowed.clone(), heron_home.clone(), key.clone()],
            write: vec![allowed.clone(), heron_home.clone()],
            egress: None,
            database_dirs: vec![],
        };
        let prefix =
            wrap(&cfg, &ws, &profile).expect("an MCP child is wrapped where a sandbox exists");
        let home_out = mcp_cat(&prefix, &cat, &heron_home.join("notes.txt"), &ws);
        assert!(
            !home_out.contains("HERON-HOME-SENTINEL"),
            "Heron's home was readable:\n{home_out}"
        );
        if active(&cfg) == Kind::Seatbelt {
            let key_out = mcp_cat(&prefix, &cat, &key, &ws);
            assert!(
                !key_out.contains("PRIVATE-KEY-SENTINEL"),
                "a private key was readable:\n{key_out}"
            );
        }
        assert!(
            mcp_cat(&prefix, &cat, &ws.join("ok.txt"), &ws).contains("WORKSPACE-SENTINEL"),
            "the working folder was not readable"
        );
        assert!(
            mcp_cat(&prefix, &cat, &allowed.join("data.txt"), &ws).contains("DECLARED-SENTINEL"),
            "a declared folder was not readable"
        );
        let planted = heron_home.join("planted.txt");
        let written = allowed.join("written.txt");
        let script = format!(
            "printf '%s' 'DECLARED-WRITE' > '{}' ; printf '%s' 'PLANTED' > '{}'",
            written.display(),
            planted.display()
        );
        let out = std::process::Command::new(&prefix.0)
            .args(&prefix.1)
            .arg(sh)
            .arg("-c")
            .arg(&script)
            .current_dir(&ws)
            .env_clear()
            .env("PATH", "/usr/bin:/bin")
            .output()
            .unwrap();
        assert!(
            !planted.exists(),
            "the child wrote Heron's home: {}{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
        assert_eq!(
            std::fs::read_to_string(&written).unwrap(),
            "DECLARED-WRITE",
            "a declared folder was not writable: {}{}",
            String::from_utf8_lossy(&out.stdout),
            String::from_utf8_lossy(&out.stderr)
        );
    }

    #[test]
    fn linux_secrets_cover_browser_profiles_and_keyrings() {
        for path in [
            ".mozilla", ".config/google-chrome", ".config/chromium", ".config/BraveSoftware", ".config/microsoft-edge", ".local/share/keyrings", ".config/vivaldi", ".config/opera", ".thunderbird",
            ".password-store", ".local/share/kwalletd", "snap/firefox", "snap/chromium", "snap/brave", "snap/opera", "snap/thunderbird", ".var/app",
        ] {
            assert!(LINUX_SECRETS.contains(&path), "{path} is missing from LINUX_SECRETS");
        }
    }

    #[test]
    fn blocked_hint_names_the_closed_secret_stores() {
        let empty = blocked_hint(&[]);
        let named = blocked_hint(&[PathBuf::from("/home/u/Documents")]);
        for text in [&empty, &named] {
            for needle in ["Secrets", ".mozilla", "Chrome", "Chromium", "Brave", "Edge", "keyrings", "Heron's own data stay closed"] {
                assert!(text.contains(needle), "{needle} missing from {text}");
            }
        }
        assert!(named.contains("/home/u/Documents"), "{named}");
        assert!(named.contains("operating system"), "{named}");
    }
}

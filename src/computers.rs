//! The owner's other computers, reached with the owner's own `ssh`. The owner adds each one by name;
//! the `other_computer` tool runs commands there. docs/features/other-computers.md
//!
//! - The model names a computer, never an address, so it can only reach what the owner added.
//! - Heron's sandbox does not reach over there, so a command counts as a change outside this
//!   computer even when it only looks, and asks as one.
//! - Heron never accepts a computer's key for the owner, types no password, and hands on neither
//!   the owner's ssh agent nor any port.
//! - A command ends when Heron stops waiting for it, or is gone.

use crate::permissions::{classify_shell, Effect};
use crate::store::Store;
use crate::tools::{arg_str, opt_i64, opt_str, schema, FnTool, ToolCtx};
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::process::Stdio;
use std::time::Duration;
use tokio::io::AsyncWriteExt;

pub const TOOL: &str = "other_computer";
const KEY: &str = "computer:";
const MAX_INPUT: usize = 1024 * 1024;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct Computer {
    pub name: String,
    /// `user@host`, `user@host:port`, or a name from the owner's ssh configuration.
    pub address: String,
    /// Where commands start. The home folder there when empty.
    #[serde(default)]
    pub folder: String,
    /// Kept after it is removed, so that the name, and what was allowed under it, never comes to
    /// mean another computer.
    #[serde(default)]
    removed: bool,
}

fn record(store: &Store, name: &str) -> Result<Option<Computer>> {
    store.kv_read(&format!("{KEY}{name}"))?.map(|v| serde_json::from_str(&v).context("this computer's record is damaged")).transpose()
}

pub fn all(store: &Store) -> Result<Vec<Computer>> {
    Ok(store.kv_with_prefix(KEY)?.into_iter().filter_map(|(_, v)| serde_json::from_str::<Computer>(&v).ok()).filter(|c| !c.removed).collect())
}

pub fn get(store: &Store, name: &str) -> Result<Computer> {
    if let Some(c) = record(store, name)?.filter(|c| !c.removed) {
        return Ok(c);
    }
    let known: Vec<String> = all(store)?.into_iter().map(|c| c.name).collect();
    if known.is_empty() {
        bail!("No other computer was added. The user can add one with `heron computer add`.");
    }
    bail!("There is no computer called '{}'. The user added: {}.", crate::util::preview(name, 60), known.join(", "));
}

/// Check that it answers, then keep it. Returns what it said it is.
pub async fn add(store: &Store, name: &str, address: &str, folder: &str) -> Result<String> {
    let (name, address, folder) = (name.trim(), address.trim(), folder.trim());
    if name.is_empty() || name.len() > 40 || !name.chars().all(|c| c.is_ascii_alphanumeric() || "-_".contains(c)) {
        bail!("Give it a short name of letters, digits, - and _.");
    }
    split_address(address)?;
    if folder.contains(['\n', '\r', '\0']) || !(folder.is_empty() || folder.starts_with(['/', '~'])) {
        bail!("Give the folder there in full, such as ~/projects/shop.");
    }
    if let Some(old) = record(store, name)?.filter(|c| c.address != address) {
        bail!("'{name}' {} {}. Choose another name, so that what you allowed there does not count here.", if old.removed { "was the name of" } else { "is already" }, old.address);
    }
    let computer = Computer { name: name.into(), address: address.into(), folder: folder.into(), removed: false };
    let said = run(&computer, "uname -sm && pwd", None, Duration::from_secs(30), 4096).await?;
    if said.code != Some(0) {
        bail!("{name} did not take a command: {}", crate::util::preview(&format!("{} {}", said.stdout, said.stderr), 400));
    }
    store.kv_set(&format!("{KEY}{name}"), &serde_json::to_string(&computer)?)?;
    Ok(said.stdout.trim().to_string())
}

pub fn remove(store: &Store, name: &str) -> Result<()> {
    let gone = Computer { removed: true, ..get(store, name)? };
    store.kv_set(&format!("{KEY}{name}"), &serde_json::to_string(&gone)?)
}

/// The host as `ssh` takes it, and the port. Nothing in it can become an option.
fn split_address(address: &str) -> Result<(&str, Option<u16>)> {
    let (host, port) = match address.rsplit_once(':') {
        Some((host, port)) => (host, Some(port.parse::<u16>().ok().filter(|p| *p > 0).with_context(|| format!("'{port}' is not a port"))?)),
        None => (address, None),
    };
    let fine = |s: &str| !s.is_empty() && !s.starts_with('-') && s.chars().all(|c| c.is_ascii_alphanumeric() || "-_.".contains(c));
    let (user, name) = host.split_once('@').unwrap_or(("me", host));
    if !fine(user) || !fine(name) {
        bail!("Give the address as user@host or user@host:port, or a name from your ssh configuration.");
    }
    Ok((host, port))
}

/// Text as one word for a POSIX shell.
fn quoted(text: &str) -> String {
    format!("'{}'", text.replace('\'', r"'\''"))
}

/// What runs there. It is read whole before any of it runs. `sh` reads it, whatever the login shell
/// is; the command itself runs in the login shell when that is a usual one, so that programs are
/// found as in a terminal there.
///
/// The command's shell closes descriptor 3 itself. Closing it on the line that starts that shell makes
/// the `sh` of macOS free the same memory twice now and then, and the command never starts. What ends
/// the command when the connection closes is a shell of its own for the same reason: reading descriptor 3
/// in a copy of the first shell can crash it before it has ended anything.
fn script(folder: &str, command: &str, input: Option<&str>) -> String {
    let folder = match folder {
        "" | "~" | "~/" => "\"$HOME\"".to_string(),
        f => f.strip_prefix("~/").map(|rest| format!("\"$HOME\"/{}", quoted(rest))).unwrap_or_else(|| quoted(f)),
    };
    let feed = input.map(|i| format!("printf %s {} | ", quoted(i))).unwrap_or_default();
    format!(
        "{{\ncd {folder} || exit 1\nexec 3<&0 </dev/null\nsh -c 'read -r _ <&3; kill -KILL 0' >/dev/null 2>&1 &\nend=$!\n\
         case \"${{SHELL##*/}}\" in bash|zsh|ksh) with=$SHELL;; *) with=sh;; esac\n\
         {feed}\"$with\" -l -c {}\ncode=$?\nkill -KILL \"$end\" 2>/dev/null\nexit \"$code\"\n}}\n",
        quoted(&format!("exec 3<&-\n{command}"))
    )
}

struct Said {
    stdout: String,
    stderr: String,
    /// None when it was still running and was ended.
    code: Option<i32>,
}

async fn run(computer: &Computer, command: &str, input: Option<&str>, limit: Duration, keep: usize) -> Result<Said> {
    if command.contains('\0') || input.is_some_and(|i| i.contains('\0')) {
        bail!("Text with a zero byte cannot be sent.");
    }
    let (host, port) = split_address(&computer.address)?;
    let mut cmd = tokio::process::Command::new("ssh");
    cmd.env_clear();
    for name in ["HOME", "PATH", "USER", "LOGNAME", "LANG", "SSH_AUTH_SOCK", "SystemRoot", "USERPROFILE", "TMPDIR", "TEMP"] {
        if let Some(value) = std::env::var_os(name) {
            cmd.env(name, value);
        }
    }
    for option in ["BatchMode=yes", "ConnectTimeout=15", "ServerAliveInterval=15", "ServerAliveCountMax=4", "ForwardAgent=no", "ForwardX11=no", "ClearAllForwardings=yes", "PermitLocalCommand=no", "ControlMaster=no", "RequestTTY=no"] {
        cmd.args(["-o", option]);
    }
    if let Some(port) = port {
        cmd.args(["-p", &port.to_string()]);
    }
    cmd.args(["--", host, "exec sh"]).stdin(Stdio::piped()).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
    let mut child = cmd.spawn().context("starting ssh")?;
    let mut stdin = child.stdin.take().context("ssh takes no input")?;
    let (out, err) = (child.stdout.take(), child.stderr.take());
    let script = script(&computer.folder, command, input);
    let work = async {
        // An ssh that could not connect is gone already, and says why below.
        let _ = stdin.write_all(script.as_bytes()).await;
        let _ = stdin.flush().await;
        let (out, err, status) = tokio::join!(crate::tools::shell::read_capped(out, keep), crate::tools::shell::read_capped(err, keep), child.wait());
        status.map(|status| (out, err, status))
    };
    let waited = tokio::time::timeout(limit, work).await;
    // Closing it ends whatever still runs there.
    drop(stdin);
    let text = |(bytes, cut): (Vec<u8>, bool)| format!("{}{}", String::from_utf8_lossy(&bytes), if cut { "\n[more output than can be kept; the rest was discarded]" } else { "" });
    let Ok(done) = waited else {
        return Ok(Said { stdout: String::new(), stderr: String::new(), code: None });
    };
    let (out, err, status) = done?;
    let (stdout, stderr, code) = (text(out), text(err), status.code().unwrap_or(-1));
    if code == 255 {
        let hint = if stderr.contains("Host key verification failed") {
            format!(" Connect once in a terminal with `ssh {}{host}` and compare the key it shows, then try again.", port.map(|p| format!("-p {p} ")).unwrap_or_default())
        } else if stderr.contains("Permission denied") {
            " Heron types no password: set up a key for it that needs none, or load it into your ssh agent.".to_string()
        } else {
            String::new()
        };
        bail!("{} cannot be reached: {}.{hint}", computer.name, crate::util::preview(stderr.trim().trim_end_matches('.'), 300));
    }
    Ok(Said { stdout, stderr, code: Some(code) })
}

fn summary(args: &Value) -> String {
    let text = |key| args.get(key).and_then(Value::as_str).unwrap_or("");
    format!("{}: {}", text("computer"), text("command"))
}

/// As a local command, but never less than a change outside this computer.
fn effect_of(command: &str) -> Effect {
    match classify_shell(command) {
        Effect::LocalRead | Effect::ProcessExec => Effect::ExternalWrite,
        more => more,
    }
}

fn risk(args: &Value, _: &ToolCtx) -> Effect {
    effect_of(args.get("command").and_then(Value::as_str).unwrap_or(""))
}

fn detail(args: &Value, ctx: &ToolCtx) -> String {
    let command = args.get("command").and_then(Value::as_str).unwrap_or("");
    let at = match args.get("computer").and_then(Value::as_str).map(|n| get(&ctx.store, n)) {
        Some(Ok(c)) => format!("On {} ({}), in {}", c.name, c.address, if c.folder.is_empty() { "the home folder" } else { &c.folder }),
        _ => "On a computer that was not added".into(),
    };
    let input = opt_str(args, "input").map(|i| format!("\n\nIt is given this text:\n{}", crate::tools::card::whole(i))).unwrap_or_default();
    format!("{at}, outside Heron's sandbox:\n\n{command}{input}")
}

async fn call(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let computer = get(&ctx.store, arg_str(args, "computer")?)?;
    let command = arg_str(args, "command")?;
    let input = opt_str(args, "input");
    if input.is_some_and(|i| i.len() > MAX_INPUT) {
        bail!("That is too much text for one command. Send at most 1 MB at a time.");
    }
    let secs = opt_i64(args, "timeout_secs").unwrap_or(ctx.cfg.agent.tool_timeout_secs as i64).clamp(1, 1800) as u64;
    let keep = (ctx.cfg.agent.max_tool_output_chars * 4).clamp(64 * 1024, 4 * 1024 * 1024);
    crate::capability_gate::take(crate::capability_gate::ActionKind::Shell, &crate::capability_gate::target_of(TOOL, args), ctx)?.ensure(crate::capability_gate::ActionKind::Shell)?;
    let said = run(&computer, command, input, Duration::from_secs(secs), keep).await?;
    Ok(match said.code {
        Some(code) => format!("[on {}]\n{}", computer.name, crate::vm::format_exec(&said.stdout, &said.stderr, code)),
        None => format!("[on {}: still running after {secs}s, so it was ended. For long work raise timeout_secs.]", computer.name),
    })
}

/// Its description names the computers, so the model knows them without asking.
pub fn describe(store: &Store) -> Option<String> {
    let known = all(store).unwrap_or_default();
    let list: Vec<String> = known.iter().map(|c| format!("{} (starts in {})", c.name, if c.folder.is_empty() { "the home folder" } else { &c.folder })).collect();
    (!list.is_empty()).then(|| format!("{DESCRIPTION} Computers: {}.", list.join(", ")))
}

const DESCRIPTION: &str = "Run a shell command on another computer of the user's and return its output and exit code. Each call starts in that computer's folder. To write a file there, give its text as `input` to a command such as `cat > notes.txt`. Your other tools work on this computer only.";

pub fn tool() -> FnTool {
    FnTool {
        name: TOOL,
        description: DESCRIPTION,
        parameters: schema(
            json!({"computer": {"type": "string", "description": "Its name"}, "command": {"type": "string"}, "input": {"type": "string", "description": "Text the command reads from its standard input"}, "timeout_secs": {"type": "integer", "description": "Default 120, max 1800"}}),
            &["computer", "command"],
        ),
        summary,
        risk,
        detail: Some(detail),
        // What another computer prints is not known to be the owner's words.
        untrusted: true,
        target: None,
        run: |a, c| Box::pin(call(a, c)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn an_address_is_never_an_option() {
        assert_eq!(split_address("me@mini.local:2222").unwrap(), ("me@mini.local", Some(2222)));
        assert_eq!(split_address("mini").unwrap(), ("mini", None));
        for bad in ["", "-oProxyCommand=x", "me@-oProxyCommand=x", "a b", "me@host:x", "me@host:0", "me@h;ls", "@host", "me@", "ssh://me@host"] {
            assert!(split_address(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn nothing_there_is_only_a_look_and_dangerous_things_stay_dangerous() {
        for (command, effect) in [("ls", Effect::ExternalWrite), ("cargo build", Effect::ExternalWrite), ("cat server.key", Effect::SensitiveRead), ("rm -rf build", Effect::Privileged), ("rm -rf /", Effect::Forbidden)] {
            assert_eq!(effect_of(command), effect, "{command}");
        }
    }
}

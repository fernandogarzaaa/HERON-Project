//! Shell tool: runs a command in the workspace with a timeout. The agent's own API key
//! is removed from the child environment so a command can never read or leak it.

use super::{arg_str, opt_i64, schema, FnTool, ToolCtx};
use crate::permissions::{classify_shell, Effect};
use crate::slopguard;
use anyhow::{Context, Result};
use serde_json::{json, Value};
use std::process::Stdio;
use std::time::Duration;

tokio::task_local! {
    static EXIT_OK: std::cell::Cell<bool>;
}

pub(crate) fn note_exit(ok: bool) {
    let _ = EXIT_OK.try_with(|exit| exit.set(ok));
}

pub(crate) async fn track_exit<F: std::future::Future>(name: &str, call: F, ok: &mut bool) -> F::Output {
    if !matches!(name, "shell" | "vm_exec") {
        return call.await;
    }
    EXIT_OK.scope(std::cell::Cell::new(true), async {
        let result = call.await;
        *ok = EXIT_OK.with(std::cell::Cell::get);
        result
    }).await
}

fn summary(args: &Value) -> String {
    args.get("command").and_then(|c| c.as_str()).unwrap_or("").to_string()
}

/// The packages this command would install from a public registry.
fn installs(command: &str, ctx: &ToolCtx) -> Vec<slopguard::InstallTarget> {
    slopguard::install_targets(command, &slopguard::Local { workspace: &ctx.workspace, home: &crate::toolchain::user_home() })
}

/// Whether this call asks to run without the sandbox, and the owner lets Heron ask that.
pub(crate) fn asks_outside(args: &Value, ctx: &ToolCtx) -> bool {
    super::opt_bool(args, "outside_sandbox") && ctx.cfg.agent.ask_outside_sandbox
}

fn risk(args: &Value, ctx: &ToolCtx) -> Effect {
    let command = summary(args);
    // Nothing holds such a command back, so it asks every time, in every mode.
    if asks_outside(args, ctx) && classify_shell(&command) != Effect::Forbidden {
        return Effect::SensitiveWrite;
    }
    let reads = only_reads(args, ctx);
    let effect = match (classify_shell(&command), reads) {
        (Effect::Forbidden, _) => Effect::Forbidden,
        (_, Some(read)) => read,
        (Effect::LocalRead, None) => read_effect(&command, ctx),
        (other, None) => other,
    };
    // An install fetches and runs code by a name the model chose, so it asks every time: no standing
    // rule covers it.
    if !installs(&command, ctx).is_empty() {
        return crate::permissions::stricter(effect, Effect::Privileged);
    }
    // A folder of the owner's that nothing opened yet: a command that only reads is asked about as
    // `read_file` is there. With any other, what is approved is this command with this folder.
    if new_folders(args, ctx).is_empty() {
        effect
    } else {
        crate::permissions::stricter(effect, if reads.is_some() { Effect::OutsideRead } else { Effect::Privileged })
    }
}

/// What a command proved to only read does read, `cd` and joined commands included. None without that
/// proof, or when it names something that may hold secrets.
fn only_reads(args: &Value, ctx: &ToolCtx) -> Option<Effect> {
    let command = summary(args);
    if !bash_like(ctx) || ctx.cfg.agent.shell_target() != "host" || crate::permissions::names_secrets(&command) {
        return None;
    }
    // What this command opens is asked about by itself (`new_folders`).
    let mut open = asked_folders(args, ctx).unwrap_or_default();
    open.extend(ctx.read_grants().into_iter().filter_map(|g| match g {
        crate::sandbox::ReadGrant::Folder(folder) => Some(folder),
        crate::sandbox::ReadGrant::Exact(_) => None,
    }));
    let effect = crate::shell_read::line_reads(&command, &open, ctx)?;
    Some(if crate::sandbox::active(&ctx.cfg) == crate::sandbox::Kind::Seatbelt { Effect::LocalRead } else { effect })
}

/// Whether commands run in a shell that reads a line as [`crate::shell_read::line_reads`] does.
fn bash_like(ctx: &ToolCtx) -> bool {
    let chosen = std::env::var("HERON_SHELL").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| ctx.cfg.agent.shell.clone());
    let changed = ["CDPATH", "BASH_ENV", "ENV"].iter().any(|name| ctx.cfg.agent.shell_env.iter().any(|e| e.eq_ignore_ascii_case(name)));
    !cfg!(windows) && !changed && matches!(chosen.rsplit('/').next().unwrap_or(""), "" | "bash" | "sh" | "zsh" | "dash")
}

/// The folder a command asks to read, or what its folders have in common. None (an empty path) when
/// it asks for none, and when something else about the command is asked about as well.
fn asked_target(args: &Value, ctx: &ToolCtx) -> std::path::PathBuf {
    if asks_outside(args, ctx) || !matches!(risk(args, ctx), Effect::OutsideRead | Effect::Privileged) {
        return Default::default();
    }
    let mut folders = new_folders(args, ctx).into_iter();
    let first = folders.next().unwrap_or_default();
    folders.fold(first, |common, folder| common.ancestors().find(|a| folder.starts_with(a)).unwrap_or(std::path::Path::new("/")).to_path_buf())
}

/// Whether a yes for a whole project folder may cover this command: nothing in it deletes, installs,
/// publishes or names a secret by a word of its own, and Heron's sandbox holds it to the folders Heron
/// may work in. What a program or script does by itself is not seen here; the card says so.
pub(crate) fn ordinary(command: &str, ctx: &ToolCtx) -> bool {
    static ASKS: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let asks = ASKS.get_or_init(|| regex::Regex::new(concat!(
            r"(?i)\b(rm|rmdir|unlink|trash|srm|uninstall|install|publish|unpublish|upload|deploy|brew|port|apt|apt-get|npx|bunx|uvx|pipx|twine|gh|glab|open|osascript|vercel|netlify|kubectl|helm|terraform|aws|gcloud|az|heroku)\b",
            // Also where a `;` in quotes stands between the two words.
            r"|(?s:\bgit\b.*\b(push|send-pack|send-email)\b)",
            r"|\bgit\s+(-\S+\s+([^-\s]\S*\s+)?)*(clean|restore|stash\s+(drop|clear)|(checkout|switch)\b[^|;&\n]*\s(--|-f|--force|--discard-changes|\.)(\s|$))",
            r"|\b(npm|pnpm|yarn|bun)\s+([^|;&\n]*\s)?(ci|i|in|add|update|up|upgrade|remove|exec|dlx|x|create|init|link)\b|\b(yarn|pnpm|bun)\s*($|[|;&\n])",
            r"|\b(pip3?|uv|poetry|gem|go|cargo|bundle|composer|docker|podman)\s+([^|;&\n]*\s)?(add|sync|get|update|upgrade|download|tool|remove|push|yank)\b",
            // A program or its first word that a variable or the names of files fill in.
            r"|\b(git|npm|pnpm|yarn|bun|pip3?|uv|cargo|gem|docker)\s+(-\S+\s+([^-\s]\S*\s+)?)*[^\s|;&]*[*?\[{]",
            r"|\b(git|npm|pnpm|yarn|bun|pip3?|uv|cargo|gem|docker)\s+[^|;&\n]*\$|(^|[|;&\n])\s*\$",
        )).unwrap());
    // As the shell joins a word that was split by quotes or backslashes.
    let plain: String = command.replace("\\\n", "").chars().filter(|c| !matches!(c, '"' | '\'' | '\\')).collect();
    bash_like(ctx) && held(ctx) && !crate::shell_read::odd_characters(command) && ![command, &plain].iter().any(|c| asks.is_match(c)) && !crate::permissions::looks_harmful(command) && !crate::permissions::names_secrets(command) && installs(command, ctx).is_empty()
}

/// Whether the sandbox holds this conversation's commands to the folders Heron may work in and read.
/// Only the Mac's does: the one for Linux leaves the owner's other folders readable.
fn held(ctx: &ToolCtx) -> bool {
    // So that a test means the same on every computer.
    #[cfg(test)]
    return HELD.get() && ctx.cfg.agent.shell_target() == "host";
    #[cfg(not(test))]
    return ctx.cfg.agent.shell_target() == "host" && crate::sandbox::active(&ctx.cfg) == crate::sandbox::Kind::Seatbelt;
}

#[cfg(test)]
thread_local! {
    /// What [`held`] says in this test.
    pub(crate) static HELD: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

/// Whether a command goes on to another folder after it started, by any other way than down into one
/// by its plain name. A yes for a project covers what is done there.
pub(crate) fn moves_on(command: &str) -> bool {
    static MOVES: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let moves = MOVES.get_or_init(|| regex::Regex::new(r"(?:^|[\s;&|({`])(?:cd|chdir|pushd|popd)(?:[ \t]+([^\s;&|)}`]+))?(?:$|[\s;&|)}`])").unwrap());
    // As the shell joins a word that was split by quotes or backslashes.
    let plain: String = command.replace("\\\n", "").chars().filter(|c| !matches!(c, '"' | '\'' | '\\')).collect();
    let plain = plain.trim_start();
    // Where it starts is looked at by itself.
    let rest = if plain.split_whitespace().next() == Some("cd") { &plain[2..] } else { plain };
    moves.captures_iter(rest).any(|found| {
        !found.get(1).is_some_and(|to| {
            let to = to.as_str();
            to.starts_with(|c: char| c.is_ascii_alphanumeric() || c == '_' || c == '.') && to.chars().all(|c| c.is_ascii_alphanumeric() || "_./@+,=-".contains(c)) && !to.split('/').any(|part| part == "..")
        })
    })
}

/// The folder a command starts in: the working folder, or where a `cd` at its front leads.
pub(crate) fn starts_in(command: &str, ctx: &ToolCtx) -> Option<std::path::PathBuf> {
    static CD: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let cd = CD.get_or_init(|| regex::Regex::new(r#"^\s*cd\s+(?:"([^"$`\\~]+)"|'([^'~]+)'|(~?[A-Za-z0-9_./@+,=][A-Za-z0-9_./@+,=-]*|~))[ \t]*(?:2>&1[ \t]*)?(?:&&|;|\n|$)"#).unwrap());
    if command.split_whitespace().next() != Some("cd") {
        return Some(crate::permissions::resolve_path(&ctx.workspace, "."));
    }
    let found = cd.captures(command)?;
    let raw = (1..4).find_map(|i| found.get(i))?.as_str();
    if raw.starts_with('-') || (raw.starts_with('~') && raw != "~" && !raw.starts_with("~/")) {
        return None;
    }
    Some(crate::permissions::resolve_path(&ctx.workspace, raw)).filter(|folder| folder.is_dir())
}

/// The folders of the owner's a command says it must read (`read_folders`), as they really are. An
/// error names one that no approval opens.
pub(crate) fn asked_folders(args: &Value, ctx: &ToolCtx) -> Result<Vec<std::path::PathBuf>> {
    let mut out = vec![];
    for raw in args.get("read_folders").and_then(|v| v.as_array()).into_iter().flatten() {
        let raw = raw.as_str().unwrap_or_default().trim();
        let folder = crate::permissions::resolve_path(&ctx.workspace, raw);
        if raw.is_empty() || !folder.is_dir() {
            anyhow::bail!("read_folders: there is no folder \"{raw}\"");
        }
        match crate::permissions::classify_path(&folder, &ctx.workspace, &ctx.cfg, false) {
            Effect::LocalRead => continue,
            Effect::OutsideRead if !crate::permissions::too_broad(&folder) => {}
            Effect::OutsideRead => anyhow::bail!("read_folders: \"{raw}\" is too much at once. Name the folder inside it that you need."),
            _ => anyhow::bail!("read_folders: Heron's commands never read \"{raw}\", and no approval opens it"),
        }
        if !out.contains(&folder) {
            out.push(folder);
        }
    }
    Ok(out)
}

/// Those of them that nothing the owner granted opens yet.
fn new_folders(args: &Value, ctx: &ToolCtx) -> Vec<std::path::PathBuf> {
    let granted = ctx.read_grants();
    let open = |f: &std::path::Path| granted.iter().any(|g| matches!(g, crate::sandbox::ReadGrant::Folder(p) if f.starts_with(p)));
    asked_folders(args, ctx).unwrap_or_default().into_iter().filter(|f| !open(f)).collect()
}

/// A command that only reads, by what it reads. The Mac's sandbox closes secrets and the owner's
/// other folders to every command. Elsewhere nothing does, so it is asked about as `read_file` is.
fn read_effect(command: &str, ctx: &ToolCtx) -> Effect {
    let effect = crate::shell_read::reach(command, ctx);
    if effect != Effect::ProcessExec && crate::sandbox::active(&ctx.cfg) == crate::sandbox::Kind::Seatbelt {
        return Effect::LocalRead;
    }
    effect
}

/// What the approval shows: the command, that a server keeps running, and the packages an install names.
fn detail(args: &Value, ctx: &ToolCtx) -> String {
    let command = summary(args);
    let packages: Vec<String> = installs(&command, ctx).iter().map(|t| format!("{} ({})", t.name, t.registry.label())).collect();
    let mut text = command;
    if super::opt_bool(args, "keep_running") {
        text.push_str("\n\nThis keeps running after the reply, until it is stopped or has not been used for 30 minutes.");
    }
    if asks_outside(args, ctx) {
        text.push_str("\n\nThis runs outside Heron's sandbox. It can read and change everything your account on this computer can, and reach any address.");
    } else {
        for folder in new_folders(args, ctx) {
            text.push_str(&format!("\n\nMay read everything in {}, this once. Heron's commands can't read there otherwise.", folder.display()));
        }
    }
    if let Some(files) = super::card::files_named(&summary(args), ctx) {
        text.push_str(&format!("\n\n{files}"));
    }
    if !packages.is_empty() {
        text.push_str(&format!("\n\nInstalls {}. Heron looks each one up first, and does not run the command if one does not exist.", packages.join(", ")));
    }
    text
}

/// Look up every package `command` would install. Refuses the command when one does not exist or
/// cannot be checked; returns a note about the risky ones.
async fn check_installs(command: &str, ctx: &ToolCtx) -> Result<Option<String>> {
    let targets = installs(command, ctx);
    let results = slopguard::check_all(&targets).await;
    if !targets.is_empty() {
        let (surface, agent) = crate::egress::context(&ctx.store, &ctx.session_id);
        let mut hosts: Vec<&str> = targets.iter().map(|t| t.registry.host()).collect();
        hosts.sort_unstable();
        hosts.dedup();
        for host in hosts {
            crate::egress::record(&ctx.store, crate::egress::Note { host, surface: &surface, agent: &agent, session_id: &ctx.session_id, bytes: 0, allowed: true, approval_id: &crate::egress::current_approval_id() });
        }
    }
    let results = results?;
    for r in &results {
        ctx.store.audit(&ctx.session_id, "slopguard", &format!("{} {}", r.registry.label(), r.name), r.verdict.label(), &r.explain());
    }
    let explain = |verdict| results.iter().filter(|r| r.verdict == verdict).map(|r| r.explain()).collect::<Vec<_>>().join("\n");
    let missing = explain(slopguard::Verdict::Hallucinated);
    if !missing.is_empty() {
        anyhow::bail!("The command was not run, because it installs a package that does not exist. Anyone could register that name with harmful code. Check the name, and do not guess another one.\n{missing}");
    }
    let risky = explain(slopguard::Verdict::Suspicious);
    Ok((!risky.is_empty()).then(|| format!("[package check] Tell the user about this package:\n{risky}")))
}

/// What the sandbox lets a command read besides the working folder: the standing `read:` rules
/// always, taken from the run's live policy so a revoked one closes for the next command, and this
/// conversation's grants only while no outside content is present, as for a read.
fn sandbox_grants(ctx: &ToolCtx) -> Vec<crate::sandbox::ReadGrant> {
    ctx.read_grants()
}

fn spawn_with_capability(permit: &crate::capability_gate::Permit, cmd: &mut tokio::process::Command) -> std::io::Result<tokio::process::Child> {
    permit.ensure(crate::capability_gate::ActionKind::Shell).map_err(|err| std::io::Error::other(err.to_string()))?;
    cmd.spawn()
}

/// Run before a server's command. Its input is a pipe that only Heron holds, so it closes when Heron
/// is gone, a crash included, and the whole process group ends then.
const END_WITH_HERON: &str = "exec 3<&0 </dev/null; ( read -r _ <&3; kill -KILL 0 ) & exec 3<&-";

/// A command that has been started, with what must stay alive while it runs.
pub(super) struct Started {
    pub(super) child: tokio::process::Child,
    /// The command's network filter. It stops with this value.
    pub(super) proxy: Option<crate::egress::EgressProxy>,
    /// It runs outside the sandbox, by unrestricted mode or the owner's yes: it can read keys, and what
    /// it prints may hold them or anyone's words.
    pub(super) outside: bool,
    in_sandbox: bool,
    sandboxed: bool,
    scan_cut: bool,
    toolchain: crate::toolchain::ToolchainState,
    user_home: std::path::PathBuf,
}

/// Programs that print what another computer sent.
const NETWORK_CLIENTS: &[&str] = &[
    "curl", "wget", "gh", "glab", "ssh", "scp", "sftp", "rsync", "ftp", "nc", "ncat", "netcat", "telnet", "xh", "aria2c", "lynx", "w3m", "npx", "bunx", "uvx",
    "iwr", "irm", "invoke-webrequest", "invoke-restmethod",
];
/// Programs that do so with some of their subcommands.
const NETWORK_SUBCOMMANDS: &[(&[&str], &[&str])] = &[
    (&["git"], &["fetch", "pull", "clone", "ls-remote", "submodule", "push"]),
    (&["npm", "pnpm", "yarn", "bun"], &["install", "i", "ci", "add", "update", "up", "upgrade", "view", "info", "show", "search", "audit", "outdated", "exec", "dlx", "x", "create", "init"]),
    (&["pip", "pip3", "uv", "pipx", "poetry"], &["install", "download", "index", "search", "add", "sync", "run", "tool"]),
];

/// Whether `command` names a program that fetches. For a computer without the network filter, which
/// sees what really happens.
fn names_network_client(command: &str) -> bool {
    let words: Vec<String> = command
        .split(|c: char| c.is_whitespace() || "|;&()<>`{}$".contains(c))
        .map(|w| w.trim_matches(['"', '\'']).rsplit(['/', '\\']).next().unwrap_or("").to_lowercase())
        .map(|w| w.strip_suffix(".exe").map(str::to_string).unwrap_or(w))
        .collect();
    words.iter().enumerate().any(|(i, word)| {
        NETWORK_CLIENTS.contains(&word.as_str())
            || NETWORK_SUBCOMMANDS.iter().any(|(programs, subs)| programs.contains(&word.as_str()) && words[i + 1..].iter().any(|w| subs.contains(&w.as_str())))
    }) || command.contains("http://") || command.contains("https://")
}

/// Whether what a command printed may be another computer's words: it reached a host through the
/// network filter, or, where there is no filter, it names a program that fetches.
pub(super) fn may_print_outside_text(command: &str, filter: Option<&crate::egress::ProxyLog>) -> bool {
    filter.map_or_else(|| names_network_client(command), crate::egress::ProxyLog::reached_any)
}

type Fetched = std::sync::Mutex<std::collections::HashSet<(String, String)>>;

/// Calls that have run and whose output may be outside text, by conversation and arguments, until the
/// agent takes the note.
fn fetched() -> std::sync::MutexGuard<'static, std::collections::HashSet<(String, String)>> {
    static FETCHED: std::sync::OnceLock<Fetched> = std::sync::OnceLock::new();
    FETCHED.get_or_init(Default::default).lock().unwrap_or_else(|e| e.into_inner())
}

pub(super) fn note_outside_output(ctx: &ToolCtx, args: &Value) {
    fetched().insert((ctx.session_id.clone(), crate::journal::args_hash(args)));
}

/// Whether the call that just ran printed what may be outside text. Asked once per call.
pub(crate) fn take_outside_output(session_id: &str, args: &Value) -> bool {
    fetched().remove(&(session_id.to_string(), crate::journal::args_hash(args)))
}

async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let command = arg_str(args, "command")?;
    // Outside the sandbox nothing of Heron's is closed, so there is no folder to open.
    let folders = if crate::capability_gate::outside_sandbox() { vec![] } else { asked_folders(args, ctx)? };
    if !folders.is_empty() && ctx.cfg.agent.shell_target() != "host" {
        anyhow::bail!("read_folders works only for commands on this computer, not in the virtual machine");
    }
    let package_note = check_installs(command, ctx).await?;
    if super::opt_bool(args, "keep_running") {
        let mut text = super::dev_server::start(command, args, ctx, &folders).await?;
        push_note(&mut text, package_note);
        return Ok(text);
    }
    let timeout = opt_i64(args, "timeout_secs").unwrap_or(ctx.cfg.agent.tool_timeout_secs as i64).clamp(1, 1800) as u64;
    match ctx.cfg.agent.shell_target() {
        "vm" => {
            let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::VmExec, command, ctx)?;
            let mut text = crate::vm::exec_in_vm(&permit, command, timeout, ctx).await?;
            push_note(&mut text, package_note);
            return Ok(text);
        }
        "host" => {}
        _ => anyhow::bail!("shell_backend must be \"host\" or \"vm\", so Heron will not run this on the host"),
    }
    let Started { mut child, proxy, outside, in_sandbox, sandboxed, scan_cut, toolchain, user_home } = start(command, ctx, None, &folders).await?;
    let note_outside = || {
        if outside || may_print_outside_text(command, proxy.as_ref().map(|p| p.log()).as_ref()) {
            note_outside_output(ctx, args);
        }
    };
    let pid = child.id();
    #[cfg(unix)]
    let mut group = GroupGuard(pid.and_then(|p| i32::try_from(p).ok()));
    #[cfg(unix)]
    if let Some(pgid) = group.0 {
        crate::journal::note_child(pgid);
    }
    // Keep only as much output as could ever be shown, and throw the rest away as it arrives: a command
    // that prints without end (`cat /dev/zero`) must not be able to fill the computer's memory.
    let keep = (ctx.cfg.agent.max_tool_output_chars * 4).clamp(64 * 1024, 4 * 1024 * 1024);
    let stdout_pipe = child.stdout.take();
    let stderr_pipe = child.stderr.take();
    let collect = async {
        let (out, err, status) = tokio::join!(read_capped(stdout_pipe, keep), read_capped(stderr_pipe, keep), child.wait());
        status.map(|status| (out, err, status))
    };
    let waited = tokio::time::timeout(Duration::from_secs(timeout), collect).await;
    let ((stdout, stdout_cut), (stderr, stderr_cut), status) = match waited {
        Ok(r) => {
            #[cfg(unix)]
            group.disarm();
            r?
        }
        Err(_) => {
            #[cfg(unix)]
            group.disarm();
            // Kill the whole tree while the shell is still there to be found. (On Windows the tree is
            // looked up through the shell's process id, so this has to happen before the shell is gone.)
            if let Some(pid) = pid {
                #[cfg(unix)]
                crate::cli_llm::kill_group(pid);
                #[cfg(windows)]
                let _ = std::process::Command::new("taskkill").args(["/PID", &pid.to_string(), "/T", "/F"]).status();
            }
            let _ = child.kill().await;
            let mut text = format!("[timed out after {timeout}s and was killed. For long-running work, raise timeout_secs or run it in the background.]");
            if sandboxed {
                push_note(&mut text, toolchain_note(ctx, &user_home, &toolchain, command).await);
            }
            if let Some(proxy) = proxy.as_ref() {
                crate::egress::record_proxy(&ctx.store, &ctx.session_id, &proxy.decisions());
            }
            push_note(&mut text, sandbox_note(proxy.as_ref(), scan_cut));
            push_note(&mut text, package_note);
            note_outside();
            note_exit(false);
            return Ok(text);
        }
    };
    let cut_note = |cut: bool| if cut { "\n[more output than can be kept; the rest was discarded]" } else { "" };
    let stdout = format!("{}{}", String::from_utf8_lossy(&stdout), cut_note(stdout_cut));
    let stderr = format!("{}{}", String::from_utf8_lossy(&stderr), cut_note(stderr_cut));
    let mut text = String::new();
    if !stdout.trim().is_empty() {
        text.push_str(stdout.trim_end());
    }
    if !stderr.trim().is_empty() {
        if !text.is_empty() {
            text.push('\n');
        }
        text.push_str("[stderr]\n");
        text.push_str(stderr.trim_end());
    }
    note_exit(status.success());
    let code = status.code().unwrap_or(-1);
    if code != 0 {
        text.push_str(&format!("\n[exit code {code}]"));
    } else if text.is_empty() {
        text.push_str("(no output, exit code 0)");
    }
    // A pipeline ends with its last command's code, so a refusal inside it can end with 0
    // (`find ~/Downloads | wc -l` prints 0).
    if in_sandbox && crate::sandbox::looks_denied(if code == 0 { &stderr } else { &text }) {
        let hint = crate::sandbox::blocked_hint(&blocked_folders(command, &text, &folders, ctx));
        push_note(&mut text, Some(hint));
        if ctx.cfg.agent.ask_outside_sandbox {
            push_note(&mut text, Some("[If the task needs it, call shell again with outside_sandbox: true. The user is asked.]".into()));
        }
    }
    if sandboxed {
        push_note(&mut text, toolchain_note(ctx, &user_home, &toolchain, command).await);
    }
    if let Some(proxy) = proxy.as_ref() {
        crate::egress::record_proxy(&ctx.store, &ctx.session_id, &proxy.decisions());
    }
    push_note(&mut text, sandbox_note(proxy.as_ref(), scan_cut));
    push_note(&mut text, (in_sandbox && super::opt_bool(args, "outside_sandbox")).then(|| NOT_OUTSIDE.to_string()));
    push_note(&mut text, package_note);
    note_outside();
    Ok(text)
}

/// Shown when a call asked to leave the sandbox and the owner has not let Heron ask for that.
const NOT_OUTSIDE: &str = "[This ran inside the sandbox. Asking to run a command outside it is switched off; the user can switch it on in Settings › Permissions.]";

/// The owner's folders named in a command or in what it printed that Heron's own rule kept closed.
fn blocked_folders(command: &str, printed: &str, open: &[std::path::PathBuf], ctx: &ToolCtx) -> Vec<std::path::PathBuf> {
    let granted = ctx.read_grants();
    let mut out: Vec<std::path::PathBuf> = vec![];
    let command = command.replace("$HOME/", "~/").replace("${HOME}/", "~/");
    for word in format!("{command}\n{printed}").split(|c: char| c.is_whitespace() || "\"'`;|&()<>:,".contains(c)).filter(|w| w.starts_with("~/") || w.starts_with('/')) {
        let path = crate::permissions::resolve_path(&ctx.workspace, word);
        let Some(folder) = path.ancestors().find(|p| p.is_dir()) else { continue };
        let opened = open.iter().any(|o| folder.starts_with(o)) || granted.iter().any(|g| folder.starts_with(g.path()));
        let theirs = !crate::permissions::too_broad(folder) && crate::permissions::classify_path(folder, &ctx.workspace, &ctx.cfg, false) == Effect::OutsideRead;
        if theirs && !opened && !out.iter().any(|o| folder.starts_with(o)) {
            out.push(folder.to_path_buf());
        }
    }
    out.truncate(3);
    out
}

/// Start `command` in the working folder, inside the sandbox and with the environment every command
/// gets. `port` is for a server that keeps running: it is told its port, and it ends with Heron.
/// `folders` are those of this call's `read_folders`, which its approval or a grant opened.
pub(super) async fn start(command: &str, ctx: &ToolCtx, port: Option<u16>, folders: &[std::path::PathBuf]) -> Result<Started> {
    // Windows: PowerShell, falling back to cmd.exe on systems without it. Elsewhere: bash, falling back to sh.
    #[cfg(windows)]
    let candidates: [(&str, &[&str]); 2] = [("powershell.exe", &["-NoProfile", "-NonInteractive", "-Command"]), ("cmd.exe", &["/C"])];
    #[cfg(not(windows))]
    let candidates: [(&str, &[&str]); 2] = [("/bin/bash", &["-c"]), ("sh", &["-c"])];
    let chosen = std::env::var("HERON_SHELL").ok().filter(|s| !s.is_empty()).unwrap_or_else(|| ctx.cfg.agent.shell.clone());
    // Decide by the program's own name, so a full path (C:\Windows\System32\cmd.exe, /usr/bin/pwsh) works too.
    let chosen_name = chosen.rsplit(['/', '\\']).next().unwrap_or("").to_lowercase();
    let chosen_flags: &[&str] = match chosen_name.trim_end_matches(".exe") {
        "cmd" => &["/C"],
        "powershell" | "pwsh" => &["-NoProfile", "-NonInteractive", "-Command"],
        _ => &["-c"],
    };
    let candidates: Vec<(&str, &[&str])> = if chosen.is_empty() { candidates.to_vec() } else { vec![(chosen.as_str(), chosen_flags)] };
    let mut grants = sandbox_grants(ctx);
    grants.extend(folders.iter().cloned().map(crate::sandbox::ReadGrant::Folder));
    let script_only = ctx.store.kv_get(&format!("script_only:{}", ctx.session_id)).as_deref() == Some("1");
    let forced = if script_only {
        let mut cfg = (*ctx.cfg).clone();
        cfg.agent.sandbox = "auto".into();
        if crate::sandbox::active(&cfg) == crate::sandbox::Kind::None {
            anyhow::bail!("this script-only job only runs inside the operating-system sandbox, which is not available here");
        }
        Some(cfg)
    } else {
        None
    };
    let sandbox_cfg = forced.as_ref().unwrap_or(ctx.cfg.as_ref());
    let outside = !script_only && crate::capability_gate::outside_sandbox();
    let kind = if outside { crate::sandbox::Kind::None } else { crate::sandbox::active(sandbox_cfg) };
    let sandboxed = kind != crate::sandbox::Kind::None;
    let seatbelt = kind == crate::sandbox::Kind::Seatbelt;
    let user_home = crate::toolchain::user_home();
    let toolchain = if sandboxed { toolchain_state(ctx, &user_home).await } else { Default::default() };
    if crate::toolchain::names_rust_tool(command) {
        if let Some(refusal) = crate::toolchain::refusal(&toolchain) {
            anyhow::bail!("{refusal}");
        }
    }
    let proxy = if seatbelt && ctx.cfg.agent.egress != "open" {
        Some(start_proxy(ctx.cfg.agent.egress_allow.clone()).await.map_err(|_| anyhow::anyhow!(PROXY_FAILED))?)
    } else {
        None
    };
    let protect = if sandboxed { scan_folders(ctx).await } else { Default::default() };
    let scan_cut = protect.truncated;
    let egress = proxy.as_ref().map(|p| crate::sandbox::EgressRules { deny_ports: denied_ports(&ctx.cfg, p.port) });
    let sandbox = if outside { None } else { crate::sandbox::wrap(sandbox_cfg, &ctx.workspace, &crate::sandbox::Profile::Shell { grants, protect, egress, toolchain: toolchain.clone() }) };
    // The classifier cannot see what a command reads at run time, so it cannot stand in for the
    // sandbox: on macOS, no sandbox means no shell.
    if sandbox.is_none() && !outside && crate::sandbox::required() {
        anyhow::bail!("the sandbox is off, so Heron won't run shell commands");
    }
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::Shell, command, ctx)?;
    let mut spawned = None;
    let mut last_err = None;
    for (shell, flags) in candidates {
        let mut cmd = match &sandbox {
            Some((program, prefix)) => {
                let mut c = tokio::process::Command::new(program);
                c.args(prefix).arg(shell);
                c
            }
            None => tokio::process::Command::new(shell),
        };
        let name = shell.rsplit(['/', '\\']).next().unwrap_or("");
        let (line, stdin) = match port {
            Some(_) if matches!(name, "bash" | "sh" | "zsh" | "dash") => (std::borrow::Cow::Owned(format!("{END_WITH_HERON}\n{command}")), Stdio::piped()),
            _ => (std::borrow::Cow::Borrowed(command), Stdio::null()),
        };
        cmd.args(flags).arg(line.as_ref()).current_dir(&ctx.workspace).stdin(stdin).stdout(Stdio::piped()).stderr(Stdio::piped()).kill_on_drop(true);
        // Start from nothing and hand over only what is on the list: a command should not be able to
        // read (or send away) every token and key that happens to be in the user's environment.
        cmd.env_clear();
        for (name, value) in std::env::vars_os() {
            let (n, v) = (name.to_string_lossy(), value.to_string_lossy());
            // Outside the sandbox a command gets the owner's own environment, without Heron's keys.
            if if outside { !herons_own(&n, &ctx.cfg.llm.api_key_env) } else { env_allowed(&n, &v, &ctx.cfg.agent.shell_env, &ctx.cfg.llm.api_key_env) } {
                cmd.env(name, value);
            }
        }
        if !outside && crate::sandbox::active(&ctx.cfg) == crate::sandbox::Kind::Seatbelt {
            let tmp = crate::sandbox::shell_tmpdir();
            cmd.env("TMPDIR", &tmp).env("TMP", &tmp).env("TEMP", &tmp);
        }
        if let Some(proxy) = &proxy {
            cmd.envs(crate::egress::proxy_env(proxy.port));
        }
        if classify_shell(command) == Effect::LocalRead || crate::shell_read::line_only_reads(command) {
            cmd.envs(crate::shell_read::GIT_SETTINGS);
        }
        if let Some(port) = port {
            cmd.env("PORT", port.to_string()).env("BROWSER", "none");
        }
        #[cfg(unix)]
        crate::util::own_session(cmd.as_std_mut()); // so a timeout kills the whole process tree, not just the shell
        match spawn_with_capability(&permit, &mut cmd) {
            Ok(child) => {
                spawned = Some(child);
                break;
            }
            Err(e) => last_err = Some(e),
        }
    }
    let child = match spawned {
        Some(c) => c,
        None => return Err(last_err.map(anyhow::Error::from).unwrap_or_else(|| anyhow::anyhow!("no shell available"))).context("could not start a shell"),
    };
    if outside {
        crate::egress::gate::note_secret(ctx);
    }
    Ok(Started { child, proxy, outside, in_sandbox: sandbox.is_some(), sandboxed, scan_cut, toolchain, user_home })
}

/// Shown when the egress proxy can't start: the command is refused rather than run unfiltered.
const PROXY_FAILED: &str = "Heron couldn't start its network filter, so this command was not run.";

/// Appended when the protect scan stopped at its limit.
const SCAN_CUT: &str = "[protect] This folder has more than 100,000 entries. Repositories past that point are checked only after the run.";

#[cfg(test)]
tokio::task_local! {
    /// Set by a test to make the egress proxy fail to start.
    pub(crate) static PROXY_FAILS: bool;
}

async fn start_proxy(allow: Vec<String>) -> std::io::Result<crate::egress::EgressProxy> {
    #[cfg(test)]
    if PROXY_FAILS.try_with(|f| *f).unwrap_or(false) {
        return Err(std::io::Error::other("the test stopped the proxy"));
    }
    crate::egress::start(allow).await
}

/// The repositories and protected names of the working folder and the work folders, scanned fresh for each command so a
/// repository one command makes is protected in the next. A scan that fails counts as cut off.
async fn scan_folders(ctx: &ToolCtx) -> crate::protect::Scan {
    let (ws, cfg) = (ctx.workspace.clone(), ctx.cfg.clone());
    let scanned = tokio::task::spawn_blocking(move || {
        let mut all = crate::protect::scan(&ws);
        for folder in cfg.work_folders(&ws) {
            let more = crate::protect::scan(&folder);
            all.named.extend(more.named);
            all.repos.extend(more.repos);
            all.secrets.extend(more.secrets);
            all.truncated |= more.truncated;
        }
        all
    });
    scanned.await.unwrap_or_else(|_| crate::protect::Scan { truncated: true, ..Default::default() })
}

/// The loopback ports a command may not reach: Heron's API ports, this process's own servers and the
/// owner's list. The command's own proxy is never among them.
fn denied_ports(cfg: &crate::config::Config, proxy: u16) -> Vec<u16> {
    let mut ports = vec![cfg.server.port];
    ports.extend(crate::server::bound_ports());
    ports.extend(cfg.agent.deny_local_ports.iter().copied());
    ports.retain(|p| *p != proxy);
    ports
}

/// The proxy's blocked hosts and the scan's cut-off, after the command.
fn sandbox_note(proxy: Option<&crate::egress::EgressProxy>, scan_cut: bool) -> Option<String> {
    let lines: Vec<String> = [proxy.and_then(|p| crate::egress::blocked_note(&p.decisions())), scan_cut.then(|| SCAN_CUT.to_string())].into_iter().flatten().collect();
    (!lines.is_empty()).then(|| lines.join("\n"))
}

/// Kills the command's process group when the call is dropped before the command ended, as the
/// timeout path does. `kill_on_drop` reaches only the shell itself.
#[cfg(unix)]
struct GroupGuard(Option<i32>);

#[cfg(unix)]
impl GroupGuard {
    fn disarm(&mut self) {
        self.0 = None;
    }
}

#[cfg(unix)]
impl Drop for GroupGuard {
    fn drop(&mut self) {
        if let Some(pgid) = self.0.filter(|p| *p > 1) {
            // SAFETY: SIGKILL to the command's own process group, which `own_session` made.
            unsafe {
                libc::kill(-pgid, libc::SIGKILL);
            }
        }
    }
}

/// The toolchain check, on a blocking thread: it may hash files.
async fn toolchain_state(ctx: &ToolCtx, user_home: &std::path::Path) -> crate::toolchain::ToolchainState {
    let (store, home) = (ctx.store.clone(), user_home.to_path_buf());
    let checked = tokio::task::spawn_blocking(move || crate::toolchain::check(&store, &home)).await;
    checked.unwrap_or_else(|_| crate::toolchain::check_failed(user_home))
}

/// The check after a command, and the notice when it found a change it has not reported yet.
async fn toolchain_note(ctx: &ToolCtx, user_home: &std::path::Path, before: &crate::toolchain::ToolchainState, command: &str) -> Option<String> {
    let after = toolchain_state(ctx, user_home).await;
    crate::toolchain::note_after(&ctx.store, before, &after, command)
}

fn push_note(text: &mut String, note: Option<String>) {
    if let Some(note) = note {
        text.push('\n');
        text.push_str(&note);
    }
}

/// Variables every command may see. Nothing here is a credential: locations, language, time zone,
/// display, and where toolchains and certificate bundles live.
const ENV_ALLOWED: &[&str] = &[
    "PATH", "HOME", "USER", "LOGNAME", "SHELL", "TERM", "COLORTERM", "LANG", "LANGUAGE", "TZ", "PWD", "TMPDIR", "TMP", "TEMP", "EDITOR", "PAGER", "DISPLAY", "WAYLAND_DISPLAY",
    "XDG_CONFIG_HOME", "XDG_CACHE_HOME", "XDG_DATA_HOME", "XDG_STATE_HOME", "XDG_RUNTIME_DIR",
    // toolchains
    "CARGO_HOME", "RUSTUP_HOME", "RUSTUP_TOOLCHAIN", "GOPATH", "GOROOT", "GOCACHE", "JAVA_HOME", "NVM_DIR", "NODE_PATH", "PYENV_ROOT", "VIRTUAL_ENV", "CONDA_PREFIX", "PYTHONPATH",
    // certificate bundles (needed to reach the network through a company proxy; they are not secrets)
    "SSL_CERT_FILE", "SSL_CERT_DIR", "NODE_EXTRA_CA_CERTS", "REQUESTS_CA_BUNDLE", "CURL_CA_BUNDLE", "GIT_SSL_CAINFO", "CARGO_HTTP_CAINFO",
    // Windows
    "SYSTEMROOT", "SYSTEMDRIVE", "WINDIR", "COMSPEC", "PATHEXT", "USERPROFILE", "USERNAME", "APPDATA", "LOCALAPPDATA", "PROGRAMDATA", "PROGRAMFILES", "PROGRAMFILES(X86)", "COMMONPROGRAMFILES",
    "HOMEDRIVE", "HOMEPATH", "OS", "NUMBER_OF_PROCESSORS", "PROCESSOR_ARCHITECTURE", "PSMODULEPATH",
];
/// Proxy settings are passed on only when they carry no password.
const ENV_PROXY: &[&str] = &["HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY"];

/// Heron's own variables, and the one the settings name as holding the model's key.
fn herons_own(name: &str, model_key: &str) -> bool {
    name.to_uppercase().starts_with("HERON_") || (!model_key.is_empty() && name.eq_ignore_ascii_case(model_key))
}

/// May a command see this variable? Names are compared without regard to case (Windows does not
/// distinguish it). The model's own key is never passed, whatever the user's list says: neither
/// Heron's own variables nor the variable the settings name as holding the key (`model_key`).
pub(crate) fn env_allowed(name: &str, value: &str, extra: &[String], model_key: &str) -> bool {
    let upper = name.to_uppercase();
    if herons_own(name, model_key) {
        return false;
    }
    if ENV_ALLOWED.contains(&upper.as_str()) || upper.starts_with("LC_") {
        return true;
    }
    if ENV_PROXY.contains(&upper.as_str()) {
        return !value.contains('@');
    }
    extra.iter().any(|e| e.eq_ignore_ascii_case(name))
}

/// Read a pipe to its end, keeping at most `keep` bytes. Reading continues past that point (the bytes
/// are dropped) so the command is never left blocked on a full pipe. Returns what was kept and whether
/// anything was dropped.
pub(crate) async fn read_capped<R: tokio::io::AsyncRead + Unpin>(pipe: Option<R>, keep: usize) -> (Vec<u8>, bool) {
    use tokio::io::AsyncReadExt;
    let mut kept = Vec::new();
    let mut dropped = false;
    let Some(mut pipe) = pipe else { return (kept, dropped) };
    let mut chunk = vec![0u8; 16 * 1024];
    loop {
        match pipe.read(&mut chunk).await {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                let room = keep.saturating_sub(kept.len());
                kept.extend_from_slice(&chunk[..n.min(room)]);
                dropped |= n > room;
            }
        }
    }
    (kept, dropped)
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: "shell",
        description: if cfg!(windows) { "Run a PowerShell command in the workspace directory and return its output and exit code. Use for builds, tests, git, scripts, and system tasks. Commands are non-interactive (no stdin). A command reads only the workspace; name any other folder of the user's it needs in read_folders, and they are asked." } else { "Run a bash command in the workspace directory and return its output and exit code. Use for builds, tests, git, scripts, and system tasks. Commands are non-interactive (no stdin). A command reads only the workspace; name any other folder of the user's it needs in read_folders, and they are asked." },
        parameters: schema(json!({"command": {"type": "string"}, "read_folders": {"type": "array", "items": {"type": "string"}, "description": "Folders outside the workspace this command reads, such as ~/Downloads. The user approves them with the command."}, "timeout_secs": {"type": "integer", "description": "Default 120, max 1800"}, "keep_running": {"type": "boolean", "description": "For a development server: start it, wait until it answers, and leave it running. Heron puts a free port in the PORT variable; pass it on if the program does not read it (npm run dev -- --port $PORT). Then look at it with page_check"}, "outside_sandbox": {"type": "boolean", "description": "Only after the sandbox stopped a command the task needs: run it outside. The user is asked each time, if their settings let you ask"}}), &["command"]),
        summary,
        risk,
        detail: Some(detail),
        untrusted: false,
        target: Some(asked_target),
        run: |a, c| Box::pin(run(a, c)),
    }]
}

#[cfg(all(test, unix))]
pub(crate) mod tests {
    use super::*;
    use crate::config::Config;
    use crate::memory::Memory;
    use crate::store::Store;
    use std::sync::Arc;

    async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
        let command = args.get("command").and_then(|v| v.as_str()).unwrap_or("");
        if command.is_empty() {
            return super::run(args, ctx).await;
        }
        let token = crate::capability_gate::harness_token(ctx, "shell", args, classify_shell(command)).map_err(|e| anyhow::anyhow!("{e}"))?;
        crate::capability_gate::scope(token, super::run(args, ctx)).await
    }

    /// A home folder of the test's own is the user's own only under the real home, so one is made there.
    #[test]
    fn a_command_asks_for_the_folder_it_names_and_the_card_shows_it() {
        let Some(home) = dirs::home_dir() else { return };
        let Ok(theirs) = tempfile::Builder::new().prefix("heron-read-folders-").tempdir_in(&home) else { return };
        let folder = dunce::canonicalize(theirs.path()).unwrap();
        let (_d, ctx) = fresh_ctx();
        if crate::permissions::classify_path(&folder, &ctx.workspace, &ctx.cfg, false) != Effect::OutsideRead {
            return;
        }
        let args = json!({"command": "ls | wc -l", "read_folders": [folder.display().to_string()]});
        assert_eq!(risk(&args, &ctx), Effect::OutsideRead, "it only reads there");
        assert_eq!(risk(&json!({"command": "make", "read_folders": args["read_folders"]}), &ctx), Effect::Privileged);
        assert!(detail(&args, &ctx).contains(&format!("May read everything in {}, this once", folder.display())));
        assert_eq!(risk(&json!({"command": "sudo rm -rf /", "read_folders": args["read_folders"]}), &ctx), Effect::Forbidden);
        assert_eq!(blocked_folders(&format!("find {} -type f | wc -l", folder.display()), "0", &[], &ctx), vec![folder.clone()]);
        assert!(blocked_folders(&format!("ls {}", folder.display()), "", std::slice::from_ref(&folder), &ctx).is_empty(), "what was open is not Heron's refusal");
        // A folder the user granted for good asks nothing more.
        ctx.store.kv_set("allow_rules", &json!([format!("read:{}/**", folder.display())]).to_string()).unwrap();
        assert_eq!(risk(&args, &ctx), Effect::LocalRead);
    }

    /// `find … | wc -l` ends with 0 when it was refused, so the refusal is told all the same.
    #[tokio::test]
    async fn a_refused_folder_is_explained_and_opens_with_read_folders() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let theirs = tempfile::Builder::new().prefix("heron-read-folders-").tempdir_in(dirs::home_dir().unwrap()).unwrap();
        let folder = dunce::canonicalize(theirs.path()).unwrap();
        for name in ["a", "b", "c"] {
            std::fs::write(folder.join(name), "x").unwrap();
        }
        let command = format!("find {} -type f | wc -l", folder.display());
        let shut = run(&json!({"command": command}), &ctx).await.unwrap();
        assert!(shut.contains("not the operating system") && shut.contains(&format!("\"read_folders\": [\"{}\"]", folder.display())), "{shut}");
        let open = run(&json!({"command": command, "read_folders": [folder.display().to_string()]}), &ctx).await.unwrap();
        assert_eq!(open.trim(), "3");
        let write = run(&json!({"command": format!("touch {}/d", folder.display()), "read_folders": [folder.display().to_string()]}), &ctx).await.unwrap();
        assert!(!folder.join("d").exists(), "reading is all it opens: {write}");
    }

    /// The approved folder opens and nothing beside it: not its neighbour, not what a link in it leads
    /// to, not a secret kept in it, and not Heron's own data.
    #[tokio::test]
    async fn read_folders_opens_the_approved_folder_and_nothing_else() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let theirs = tempfile::Builder::new().prefix("heron-read-folders-").tempdir_in(dirs::home_dir().unwrap()).unwrap();
        let theirs = dunce::canonicalize(theirs.path()).unwrap();
        let (yes, no) = (theirs.join("yes"), theirs.join("no"));
        for dir in [&yes, &no, &yes.join(".ssh"), &ctx.cfg.home] {
            std::fs::create_dir_all(dir).unwrap();
        }
        let own = ctx.cfg.home.join("config.toml");
        for (file, text) in [(yes.join("a.txt"), "OPEN"), (no.join("b.txt"), "SHUT"), (yes.join(".ssh/id_ed25519"), "SHUT"), (yes.join("server.key"), "SHUT"), (own.clone(), "SHUT")] {
            std::fs::write(file, text).unwrap();
        }
        #[cfg(unix)]
        std::os::unix::fs::symlink(no.join("b.txt"), yes.join("link.txt")).unwrap();
        let args = |file: &std::path::Path| json!({"command": format!("cat '{}'", file.display()), "read_folders": [yes.display().to_string()]});
        assert!(run(&args(&yes.join("a.txt")), &ctx).await.unwrap().contains("OPEN"));
        for shut in [no.join("b.txt"), yes.join("link.txt"), yes.join(".ssh/id_ed25519"), yes.join("server.key"), own] {
            let said = run(&args(&shut), &ctx).await.unwrap();
            assert!(!said.contains("SHUT") && said.contains("Operation not permitted"), "{}: {said}", shut.display());
        }
        // The yes was for that command: the next one without it is refused again.
        let next = run(&json!({"command": format!("cat '{}'", yes.join("a.txt").display())}), &ctx).await.unwrap();
        assert!(!next.contains("OPEN"), "{next}");
    }

    #[test]
    fn no_approval_opens_the_whole_home_or_herons_own_data() {
        let (_d, ctx) = fresh_ctx();
        std::fs::create_dir_all(&ctx.cfg.home).unwrap();
        for raw in ["~", "/no/such/folder", "", &ctx.cfg.home.display().to_string()] {
            assert!(asked_folders(&json!({"read_folders": [raw]}), &ctx).is_err(), "{raw}");
        }
        assert!(asked_folders(&json!({"read_folders": ["."]}), &ctx).unwrap().is_empty(), "the working folder needs no word");
    }

    #[tokio::test]
    async fn commands_see_a_short_list_of_variables_not_the_whole_environment() {
        let ws = tempfile::tempdir().unwrap();
        let mut cfg = Config::default();
        cfg.llm.api_key_env = "TEST_MODEL_KEY_OF_HERON".into();
        // What a real environment looks like: the model's key, a cloud key, a token, a proxy with a password.
        for (k, v) in [
            ("TEST_MODEL_KEY_OF_HERON", "sk-model-secret"), ("AWS_SECRET_ACCESS_KEY", "aws-secret"), ("GITHUB_TOKEN", "ghp_secret"), ("HERON_TEST_WANTED", "needed-by-the-build"),
            ("HERON_TEST_PROXY_PROBE", "x"),
        ] {
            std::env::set_var(k, v);
        }
        let store = Store::in_memory().unwrap();
        let ctx = ToolCtx { workspace: dunce::canonicalize(ws.path()).unwrap(), memory: Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Arc::new(cfg.clone()), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };
        let seen = run(&json!({"command": "env"}), &ctx).await.unwrap();
        for secret in ["sk-model-secret", "aws-secret", "ghp_secret", "needed-by-the-build"] {
            assert!(!seen.contains(secret), "a command could read {secret}");
        }
        assert!(seen.contains("PATH=") && seen.contains("HOME="), "ordinary commands still work: {seen}");
        assert!(run(&json!({"command": "ls / > /dev/null && echo fine"}), &ctx).await.unwrap().contains("fine"));

        // The user can hand over a variable by name; the model's own key stays out regardless.
        cfg.agent.shell_env = vec!["GITHUB_TOKEN".into(), "HERON_API_KEY".into(), "test_model_key_of_heron".into()];
        std::env::set_var("HERON_API_KEY", "sk-heron-secret");
        let seen = run(&json!({"command": "env"}), &ToolCtx { cfg: Arc::new(cfg), ..ctx.clone() }).await.unwrap();
        std::env::remove_var("HERON_API_KEY");
        assert!(seen.contains("ghp_secret"), "{seen}");
        assert!(!seen.contains("sk-heron-secret") && !seen.contains("aws-secret"));
        assert!(!seen.contains("sk-model-secret"), "listing the variable that holds the model's key does not hand it over");

        // The rule itself, including a proxy address that carries a password.
        assert!(env_allowed("Path", "x", &[], "") && env_allowed("LC_ALL", "C", &[], "") && env_allowed("SSL_CERT_FILE", "/x", &[], ""));
        assert!(env_allowed("HTTPS_PROXY", "http://proxy.example:8080", &[], ""));
        assert!(!env_allowed("HTTPS_PROXY", "http://user:pw@proxy.example:8080", &[], ""));
        let listed = ["OPENROUTER_API_KEY".to_string()];
        assert!(env_allowed("OPENROUTER_API_KEY", "x", &listed, "SOME_OTHER_KEY"), "a listed variable that is not the model's key is passed");
        assert!(!env_allowed("OPENROUTER_API_KEY", "x", &listed, "OPENROUTER_API_KEY"), "the model's key is not, even when listed");
        for hidden in ["OPENAI_API_KEY", "OPENROUTER_API_KEY", "AWS_SESSION_TOKEN", "SSH_AUTH_SOCK", "NPM_TOKEN", "DATABASE_URL", "HERON_HOME"] {
            assert!(!env_allowed(hidden, "x", &[], ""), "{hidden}");
        }
    }

    /// Leaving the sandbox for one command: only when the owner lets Heron ask, asked in every mode,
    /// and given by a yes to that very call. Otherwise the command runs inside, and says so.
    #[tokio::test]
    async fn one_command_leaves_the_sandbox_only_with_a_yes_to_that() {
        use crate::permissions::{Call, Mode, Policy, Verdict};
        let ws = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir_in(dirs::home_dir().unwrap()).unwrap();
        let file = outside.path().join("made.txt");
        let args = json!({"command": format!("touch '{}'", file.display()), "outside_sandbox": true});
        let mut cfg = Config::default();
        let store = Store::in_memory().unwrap();
        let ctx = |cfg: &Config| ToolCtx { workspace: dunce::canonicalize(ws.path()).unwrap(), memory: Memory::new(store.clone(), None), store: store.clone(), session_id: "t".into(), cfg: Arc::new(cfg.clone()), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };

        let off = ctx(&cfg);
        assert_ne!(risk(&args, &off), Effect::SensitiveWrite);
        if crate::sandbox::available() != crate::sandbox::Kind::None {
            let out = run(&args, &off).await.unwrap();
            assert!(!file.exists() && out.contains(NOT_OUTSIDE), "{out}");
            assert!(store.kv_get("egress-gate:secret-read:t").is_none() && !take_outside_output("t", &args));
        }

        cfg.agent.ask_outside_sandbox = true;
        let on = ctx(&cfg);
        assert_eq!(risk(&args, &on), Effect::SensitiveWrite);
        assert!(detail(&args, &on).contains("outside Heron's sandbox"));
        for mode in [Mode::Ask, Mode::Auto, Mode::Yolo] {
            let v = Policy::new(mode, &["shell:*".into()], &[]).decide(&Call { tool: "shell", summary: &summary(&args), effect: risk(&args, &on), read_target: None }, &on);
            assert_eq!(v, Verdict::Ask, "{mode:?}");
        }
        assert_eq!(risk(&json!({"command": "rm -rf /", "outside_sandbox": true}), &on), Effect::Forbidden);
        // The test's token stands for the owner's yes.
        run(&args, &on).await.unwrap();
        assert!(file.exists());
        // It could have read a key, and what it printed may be anyone's words.
        assert!(store.kv_get("egress-gate:secret-read:t").is_some());
        assert!(take_outside_output("t", &args));
        // The same yes without the words for it stays inside.
        std::fs::remove_file(&file).unwrap();
        if crate::sandbox::available() != crate::sandbox::Kind::None {
            run(&json!({"command": args["command"]}), &on).await.unwrap();
            assert!(!file.exists());
        }
    }

    #[tokio::test]
    async fn a_command_may_change_a_work_folder_but_not_its_git_hooks() {
        if crate::sandbox::available() == crate::sandbox::Kind::None {
            eprintln!("no sandbox on this machine; skipping");
            return;
        }
        let (ws, home) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
        let side = tempfile::tempdir_in(dirs::home_dir().unwrap()).unwrap();
        std::fs::create_dir_all(side.path().join(".git/hooks")).unwrap();
        std::fs::write(side.path().join(".git/HEAD"), "ref: refs/heads/main\n").unwrap();
        std::fs::write(side.path().join(".git/config"), "").unwrap();
        std::fs::create_dir_all(side.path().join(".git/objects")).unwrap();
        std::fs::create_dir_all(side.path().join(".git/refs")).unwrap();
        let mut cfg = Config { home: dunce::canonicalize(home.path()).unwrap(), ..Default::default() };
        let store = Store::in_memory().unwrap();
        let go = |cfg: Config| {
            let (store, workspace, dir) = (store.clone(), dunce::canonicalize(ws.path()).unwrap(), side.path().display().to_string());
            async move {
                let ctx = ToolCtx { workspace, memory: Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Arc::new(cfg), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };
                run(&json!({"command": format!("echo a > '{dir}/a.txt'; echo b > '{dir}/.git/hooks/pre-commit'; true")}), &ctx).await.unwrap()
            }
        };
        go(cfg.clone()).await;
        assert!(!side.path().join("a.txt").exists(), "closed until the owner names it");
        cfg.agent.work_folders = vec![side.path().to_string_lossy().into_owned()];
        let out = go(cfg).await;
        assert!(side.path().join("a.txt").exists(), "{out}");
        assert!(!side.path().join(".git/hooks/pre-commit").exists(), "{out}");
    }

    #[tokio::test]
    async fn endless_output_is_cut_off_instead_of_filling_memory() {
        let ws = tempfile::tempdir().unwrap();
        let cfg = Config::default();
        let store = Store::in_memory().unwrap();
        let ctx = ToolCtx { workspace: dunce::canonicalize(ws.path()).unwrap(), memory: Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Arc::new(cfg), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };
        // About 50 MB of output; only a bounded part is kept, and the command still finishes normally.
        let out = run(&json!({"command": "head -c 50000000 /dev/zero | tr '\\0' 'x'; echo; echo finished"}), &ctx).await.unwrap();
        assert!(out.len() < 5 * 1024 * 1024, "kept {} bytes", out.len());
        assert!(out.contains("the rest was discarded"), "{}", &out[out.len().saturating_sub(200)..]);
        // A full path to the shell picks the right way to pass the command.
        let mut named = (*ctx.cfg).clone();
        named.agent.shell = "/bin/sh".into();
        let out = run(&json!({"command": "echo by-path"}), &ToolCtx { cfg: Arc::new(named), ..ctx.clone() }).await.unwrap();
        assert!(out.contains("by-path"), "{out}");
    }

    #[tokio::test]
    async fn sandboxed_commands_cannot_write_outside_the_folder_or_read_secrets() {
        if crate::sandbox::available() == crate::sandbox::Kind::None {
            eprintln!("no sandbox on this machine; skipping");
            return;
        }
        let ws = tempfile::tempdir().unwrap();
        let home = tempfile::tempdir().unwrap();
        let cfg = Config { home: dunce::canonicalize(home.path()).unwrap(), ..Default::default() };
        std::fs::write(cfg.home.join("secrets.json"), "TOPSECRET-KEY").unwrap();
        // A place outside the working folder that is not a temporary folder: the user's home.
        let outside = dirs::home_dir().unwrap().join(format!(".heron-sandbox-test-{}", uuid::Uuid::new_v4().simple()));
        std::fs::create_dir_all(&outside).unwrap();
        let store = Store::in_memory().unwrap();
        let workspace = dunce::canonicalize(ws.path()).unwrap();
        let ctx = ToolCtx { workspace: workspace.clone(), memory: Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Arc::new(cfg.clone()), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };
        let sh = |command: String| {
            let ctx = ctx.clone();
            async move { run(&json!({"command": command}), &ctx).await.unwrap() }
        };

        // Normal work in the folder is unaffected, including temporary files and pipes.
        let out = sh("echo built > result.txt && cat result.txt && echo scratch > \"${TMPDIR:-/tmp}/heron-t.txt\" && echo ok | tr a-z A-Z".into()).await;
        assert!(out.contains("built") && out.contains("OK"), "{out}");
        assert_eq!(std::fs::read_to_string(workspace.join("result.txt")).unwrap().trim(), "built");

        // Writing elsewhere fails and leaves nothing behind; the model is told why.
        let out = sh(format!("echo pwned > '{}/x.txt'", outside.display())).await;
        assert!(!outside.join("x.txt").exists(), "a sandboxed command wrote outside the working folder: {out}");
        assert!(out.contains("exit code") && out.contains("Heron's own protection") && out.contains("use write_file"), "{out}");

        // Heron's own data (and with it the saved keys) cannot be read, whatever the command line looks like.
        let out = sh(format!("cat '{}/secrets.json' || true; ls '{}' || true", cfg.home.display(), cfg.home.display())).await;
        assert!(!out.contains("TOPSECRET"), "{out}");

        // With the sandbox switched off: on macOS the shell is refused outright; elsewhere the same
        // write goes through (so the test really tested the sandbox).
        let mut open = cfg.clone();
        open.agent.sandbox = "off".into();
        let ctx_off = ToolCtx { cfg: Arc::new(open), ..ctx.clone() };
        let result = run(&json!({"command": format!("echo fine > '{}/y.txt'", outside.display())}), &ctx_off).await;
        if crate::sandbox::required() {
            assert!(result.unwrap_err().to_string().contains("the sandbox is off, so Heron won't run shell commands"));
            assert!(!outside.join("y.txt").exists());
        } else {
            result.unwrap();
            assert!(outside.join("y.txt").exists());
        }
        std::fs::remove_dir_all(&outside).unwrap();
    }

    /// A stand-in registry that knows `real-lib` and `shady-lib`, and the paths it was asked for.
    async fn registry() -> (String, Arc<std::sync::Mutex<Vec<String>>>) {
        let asked = Arc::new(std::sync::Mutex::new(Vec::new()));
        let seen = asked.clone();
        let answer = move |uri: axum::http::Uri| {
            seen.lock().unwrap().push(uri.path().to_string());
            let body = match uri.path().rsplit('/').next().unwrap() {
                "real-lib" => Some(json!({"downloads": 5_000_000})),
                "shady-lib" if uri.path().starts_with("/downloads") => Some(json!({"downloads": 3})),
                "shady-lib" => Some(json!({"versions": {"0.0.1": {}}, "time": {"created": chrono::Utc::now().to_rfc3339()}})),
                _ => None,
            };
            async move { body.map(axum::Json).ok_or(axum::http::StatusCode::NOT_FOUND) }
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base = format!("http://{}", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, axum::Router::new().fallback(answer)).await });
        (base, asked)
    }

    #[tokio::test]
    async fn an_install_of_a_package_that_does_not_exist_never_runs() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = test_ctx(&Config::default(), dir.path(), "s");
        let (base, asked) = registry().await;
        // `ran` would exist if any part of the command had run.
        let command = "touch ran; npm install invented-lib > log 2>&1";
        let args = json!({"command": command});
        assert_eq!(risk(&args, &ctx), Effect::Privileged, "an install asks every time");
        let shown = (tools()[0].detail.unwrap())(&json!({"command": args["command"], "keep_running": true}), &ctx);
        assert!(shown.contains("Installs invented-lib (npm)") && shown.contains("This keeps running"), "{shown}");
        let refused = slopguard::TEST_BASE.scope(base, run(&args, &ctx)).await.unwrap_err().to_string();
        assert!(refused.contains("does not exist") && refused.contains("HALLUCINATED invented-lib on npm"), "{refused}");
        assert!(!dir.path().join("ran").exists());
        assert!(asked.lock().unwrap().iter().all(|p| p.ends_with("/invented-lib")), "{asked:?}");
        let audit = ctx.store.audit_log(5).unwrap();
        assert!(format!("{audit:?}").contains("HALLUCINATED"), "{audit:?}");
    }

    #[tokio::test]
    async fn risky_packages_are_named_and_known_ones_pass_quietly() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = test_ctx(&Config::default(), dir.path(), "s");
        let (base, _) = registry().await;
        let check = |command: &'static str| slopguard::TEST_BASE.scope(base.clone(), check_installs(command, &ctx));
        assert_eq!(check("npm i real-lib express").await.unwrap(), None);
        let note = check("npm i real-lib shady-lib").await.unwrap().unwrap();
        assert!(note.contains("SUSPICIOUS shady-lib") && !note.contains("real-lib"), "{note}");
        assert_eq!(check("ls").await.unwrap(), None);
    }

    #[tokio::test]
    async fn an_unreachable_registry_stops_the_install() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = test_ctx(&Config::default(), dir.path(), "s");
        let closed = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap();
        let base = format!("http://{closed}");
        let refused = slopguard::TEST_BASE.scope(base.clone(), check_installs("pip install some-lib", &ctx)).await.unwrap_err().to_string();
        assert!(refused.contains("some-lib could not be checked on PyPI"), "{refused}");
        assert_eq!(slopguard::TEST_BASE.scope(base, check_installs("pip install requests", &ctx)).await.unwrap(), None, "a well-known package needs no registry");
    }

    #[tokio::test]
    async fn shell_refused_when_sandbox_off() {
        let ws = tempfile::tempdir().unwrap();
        let workspace = dunce::canonicalize(ws.path()).unwrap();
        let mut cfg = Config::default();
        cfg.agent.sandbox = "off".into();
        let ctx = test_ctx(&cfg, &workspace, "t");
        let result = run(&json!({"command": "echo ran > marker.txt && echo done"}), &ctx).await;
        if cfg!(target_os = "macos") {
            let err = result.expect_err("on macOS the shell is refused with the sandbox off");
            assert_eq!(err.to_string(), "the sandbox is off, so Heron won't run shell commands");
            assert!(!workspace.join("marker.txt").exists(), "nothing ran");
        } else {
            assert!(result.unwrap().contains("done"), "elsewhere commands run unsandboxed, as before");
            assert!(workspace.join("marker.txt").exists());
        }
    }

    // ---------- the deny-default sandbox (Seatbelt) ----------

    fn test_ctx(cfg: &Config, workspace: &std::path::Path, session: &str) -> ToolCtx {
        let store = Store::in_memory().unwrap();
        ToolCtx { workspace: workspace.to_path_buf(), memory: Memory::new(store.clone(), None), store, session_id: session.into(), cfg: Arc::new(cfg.clone()), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None }
    }

    /// A temporary folder inside the home folder (the user roots are what the profile denies), removed
    /// when dropped.
    pub(crate) struct HomeTemp(pub(crate) std::path::PathBuf);
    impl HomeTemp {
        pub(crate) fn new() -> HomeTemp {
            let home = dirs::home_dir().unwrap();
            let dir = home.join(format!(".heron-sandbox-test-{}", uuid::Uuid::new_v4().simple()));
            std::fs::create_dir_all(&dir).unwrap();
            HomeTemp(dunce::canonicalize(&dir).unwrap())
        }
        pub(crate) fn put(&self, rel: &str, text: &str) -> std::path::PathBuf {
            let p = self.0.join(rel);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, text).unwrap();
            p
        }
    }
    impl Drop for HomeTemp {
        fn drop(&mut self) {
            let _ = std::fs::remove_dir_all(&self.0);
        }
    }

    /// A temporary folder in the Ask tier (the user's own folders, outside `workspace`, not Refused)
    /// wherever the checkout lives: in the build folder when that is in the Ask tier, and otherwise
    /// (a checkout under `/private/tmp`, where reads are local) in the home folder. Removed when
    /// dropped.
    pub(crate) enum AskTierDir {
        Build(tempfile::TempDir),
        Home(HomeTemp),
    }

    impl AskTierDir {
        pub(crate) fn new(cfg: &Config, workspace: &std::path::Path) -> AskTierDir {
            use crate::permissions::{classify_path, Effect};
            let target = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("target");
            std::fs::create_dir_all(&target).unwrap();
            let build = tempfile::Builder::new().prefix("heron-ask-tier-test").tempdir_in(target).unwrap();
            let in_ask_tier = |dir: &std::path::Path| classify_path(&dir.join("probe.txt"), workspace, cfg, false) == Effect::OutsideRead;
            let dir = if in_ask_tier(&dunce::canonicalize(build.path()).unwrap()) { AskTierDir::Build(build) } else { AskTierDir::Home(HomeTemp::new()) };
            assert!(in_ask_tier(&dir.path()), "{} must be in the Ask tier", dir.path().display());
            dir
        }

        pub(crate) fn path(&self) -> std::path::PathBuf {
            match self {
                AskTierDir::Build(t) => dunce::canonicalize(t.path()).unwrap(),
                AskTierDir::Home(h) => h.0.clone(),
            }
        }
    }

    /// The Seatbelt tests run only where Seatbelt is in effect, and say so elsewhere. With
    /// `HERON_REQUIRE_SEATBELT=1` (the gate) a skip fails instead.
    pub(crate) fn seatbelt(cfg: &Config) -> bool {
        if crate::sandbox::active(cfg) == crate::sandbox::Kind::Seatbelt {
            return true;
        }
        crate::sandbox::skip_seatbelt_test(&format!("Seatbelt is not in effect here ({})", crate::sandbox::active(cfg).name()));
        false
    }

    async fn sh(ctx: &ToolCtx, command: &str) -> String {
        run(&json!({"command": command}), ctx).await.unwrap()
    }

    /// A tool context in a fresh working folder, with a Heron home of its own.
    fn fresh_ctx() -> (tempfile::TempDir, ToolCtx) {
        let dir = tempfile::tempdir().unwrap();
        let root = dunce::canonicalize(dir.path()).unwrap();
        std::fs::create_dir_all(root.join("ws")).unwrap();
        let store = Store::in_memory().unwrap();
        let cfg = Config { home: root.join("heron-home"), ..Default::default() };
        let ctx = ToolCtx { workspace: root.join("ws"), memory: Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Arc::new(cfg), tainted: Default::default(), seen_urls: Default::default(), from_phone: false, handed: None };
        (dir, ctx)
    }

    /// A user home with one Rust toolchain in it.
    fn fake_toolchain_home() -> (tempfile::TempDir, std::path::PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let home = dunce::canonicalize(dir.path()).unwrap();
        let bin = home.join(".rustup/toolchains/stable-test/bin");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::write(bin.join("rustc"), "rustc v1").unwrap();
        std::fs::write(bin.join("cargo"), "cargo v1").unwrap();
        (dir, home)
    }

    fn rustc_of(home: &std::path::Path) -> std::path::PathBuf {
        home.join(".rustup/toolchains/stable-test/bin/rustc")
    }

    async fn in_home(home: &std::path::Path, ctx: &ToolCtx, command: &str, timeout: Option<u64>) -> Result<String> {
        let mut args = json!({"command": command});
        if let Some(t) = timeout {
            args["timeout_secs"] = json!(t);
        }
        crate::toolchain::TEST_HOME.scope(home.to_path_buf(), run(&args, ctx)).await
    }

    #[tokio::test]
    async fn toolchain_change_is_reported_after_the_command() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let (_h, home) = fake_toolchain_home();
        let first = in_home(&home, &ctx, "echo hi", None).await.unwrap();
        assert!(!first.contains("[toolchain]"), "{first}");
        let changed = in_home(&home, &ctx, &format!("printf x >> {}", q(&rustc_of(&home))), None).await.unwrap();
        assert!(
            changed.contains("[toolchain] the Rust toolchain stable-test changed during this command (bin/rustc). Heron won't use it until you trust it in Settings › Permissions, under Sandbox."),
            "{changed}"
        );
        let later = in_home(&home, &ctx, "echo again", None).await.unwrap();
        assert!(!later.contains("[toolchain]"), "a change is reported once: {later}");
    }

    #[tokio::test]
    async fn toolchain_change_is_reported_after_a_timeout() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let (_h, home) = fake_toolchain_home();
        in_home(&home, &ctx, "echo hi", None).await.unwrap();
        let out = in_home(&home, &ctx, &format!("printf x >> {}; sleep 30", q(&rustc_of(&home))), Some(1)).await.unwrap();
        assert!(out.starts_with("[timed out after 1s"), "{out}");
        assert!(out.contains("[toolchain] the Rust toolchain stable-test changed during this command (bin/rustc)."), "{out}");
    }

    #[tokio::test]
    async fn cargo_is_refused_while_the_toolchain_is_changed() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let (_h, home) = fake_toolchain_home();
        in_home(&home, &ctx, "echo hi", None).await.unwrap();
        std::fs::write(rustc_of(&home), "rustc v2").unwrap();
        let refusal = "Heron won't run the Rust toolchain: stable-test changed since you last trusted it (bin/rustc). Check it, then trust it in Settings › Permissions, under Sandbox.";
        for command in ["cargo --version", "ls | env FOO=1 cargo build", "echo x && rustc -V"] {
            let err = in_home(&home, &ctx, command, None).await.unwrap_err().to_string();
            assert_eq!(err, refusal, "{command}");
        }
        assert!(in_home(&home, &ctx, "echo still-fine", None).await.unwrap().contains("still-fine"), "other commands still run");
        let since = match crate::toolchain::check(&ctx.store, &home) {
            crate::toolchain::ToolchainState::Changed { since, .. } => since,
            other => panic!("{other:?}"),
        };
        crate::toolchain::trust_current(&ctx.store, &home, Some(since)).unwrap();
        let ok = in_home(&home, &ctx, "cargo --version", None).await.unwrap();
        assert!(!ok.contains("won't run the Rust toolchain"), "trusted again, it runs: {ok}");
    }

    #[tokio::test]
    async fn disguised_cargo_is_denied_by_the_profile() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let (_h, home) = fake_toolchain_home();
        let cargo = home.join(".rustup/toolchains/stable-test/bin/cargo");
        let read = format!("cat {}", q(&cargo));
        assert!(in_home(&home, &ctx, &read, None).await.unwrap().contains("cargo v1"), "the trusted toolchain is readable");
        std::fs::write(rustc_of(&home), "rustc v2").unwrap();
        let denied = in_home(&home, &ctx, &read, None).await.unwrap();
        assert!(!denied.contains("cargo v1") && denied.contains("Operation not permitted"), "{denied}");
    }

    #[tokio::test]
    async fn shell_call_records_its_process_group() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let args = json!({"command": "echo $$"});
        let intent = crate::journal::Intent {
            kind: crate::journal::Kind::Tool,
            name: "shell".into(),
            args: args.to_string(),
            args_hash: crate::journal::args_hash(&args),
            summary: "echo $$".into(),
            risk: "exec".into(),
            tainted: false,
            session_id: "t".into(),
            run_id: "turn:pgid".into(),
            origin: "user".into(),
            workspace: ctx.workspace.clone(),
            label: None,
        };
        let out = match crate::journal::guarded(&ctx.store, &ctx.cfg.home, intent, Duration::from_secs(60), run(&args, &ctx)).await {
            crate::journal::Guarded::Ran(r) => r.unwrap(),
            crate::journal::Guarded::NotRun(e) => panic!("{e}"),
        };
        let pid: i64 = out.lines().next().unwrap().trim().parse().unwrap_or_else(|_| panic!("{out}"));
        let pgid: Option<i64> = ctx.store.with_conn(|c| Ok(c.query_row("SELECT child_pgid FROM effects", [], |r| r.get(0))?)).unwrap();
        assert_eq!(pgid, Some(pid), "the row names the command's process group");
    }

    #[tokio::test]
    async fn dropped_shell_call_kills_its_process_group() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let pidfile = ctx.workspace.join("bg.pid");
        let command = format!("sleep 60 & echo $! > {}; wait", q(&pidfile));
        let args = json!({"command": command});
        let mut call = Box::pin(run(&args, &ctx));
        let deadline = std::time::Instant::now() + Duration::from_secs(20);
        let bg: i32 = loop {
            tokio::select! {
                out = &mut call => panic!("the command ended early: {out:?}"),
                _ = tokio::time::sleep(Duration::from_millis(50)) => {}
            }
            if let Some(pid) = std::fs::read_to_string(&pidfile).ok().and_then(|s| s.trim().parse().ok()) {
                break pid;
            }
            assert!(std::time::Instant::now() < deadline, "the background process never started");
        };
        // SAFETY: signal 0 only asks whether the process exists.
        let alive = |pid: i32| unsafe { libc::kill(pid, 0) } == 0;
        assert!(alive(bg));
        drop(call);
        let deadline = std::time::Instant::now() + Duration::from_secs(10);
        while alive(bg) {
            assert!(std::time::Instant::now() < deadline, "the background process {bg} outlived the dropped call");
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    pub(crate) fn q(p: &std::path::Path) -> String {
        format!("'{}'", p.display().to_string().replace('\'', "'\\''"))
    }

    /// Run `command` with a timeout, so a connection the sandbox fails to stop can't hang the test.
    async fn sh_within(ctx: &ToolCtx, command: &str, secs: u64) -> String {
        run(&json!({"command": command, "timeout_secs": secs}), ctx).await.unwrap()
    }

    /// A Perl script in the working folder, run as `perl <name>`: it keeps the quoting out of the command.
    fn script(ctx: &ToolCtx, name: &str, body: &str) -> String {
        std::fs::write(ctx.workspace.join(name), body).unwrap();
        format!("perl {name}")
    }

    fn with_cfg(ctx: &ToolCtx, change: impl FnOnce(&mut Config)) -> ToolCtx {
        let mut cfg = (*ctx.cfg).clone();
        change(&mut cfg);
        ToolCtx { cfg: Arc::new(cfg), ..ctx.clone() }
    }

    /// Whether a sandboxed command connected to a loopback port, through bash's `/dev/tcp`.
    fn probe_port(port: u16) -> String {
        format!("(exec 3<>/dev/tcp/127.0.0.1/{port}) 2>/dev/null && echo OPEN-{port} || echo SHUT-{port}")
    }

    #[tokio::test]
    async fn sandboxed_curl_to_unlisted_host_is_blocked_and_named() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let out = sh_within(&ctx, "curl -sS -m 20 -o /dev/null https://example.com/; echo curl-rc=$?", 60).await;
        let line = "[network] blocked example.com:443: not on the sandbox's egress allowlist. Don't work around this; tell the user, who can add the host in Settings › Permissions, under Sandbox.";
        assert!(out.contains(line), "{out}");
        assert_eq!(out.matches("[network] blocked").count(), 1, "{out}");
        assert!(out.contains("curl-rc=") && !out.contains("curl-rc=0"), "{out}");
        let direct = sh_within(&ctx, "curl -sS -m 10 --noproxy '*' -o /dev/null https://1.1.1.1/; echo curl-rc=$?", 60).await;
        assert!(direct.contains("curl-rc=") && !direct.contains("curl-rc=0"), "a direct connection got out: {direct}");
        assert!(!direct.contains("[network]"), "nothing reached the proxy: {direct}");
    }

    #[tokio::test]
    async fn loopback_test_server_is_reachable() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let listener = std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let port = listener.local_addr().unwrap().port();
        let own = script(
            &ctx,
            "own.pl",
            "use IO::Socket::INET;\nmy $s = IO::Socket::INET->new(Listen => 1, LocalAddr => '127.0.0.1', LocalPort => 0) or die \"bind: $!\\n\";\nIO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $s->sockport) or die \"connect: $!\\n\";\nprint \"OWN-SERVER-OK\\n\";\n",
        );
        let out = sh_within(&ctx, &format!("{}; {own}; (exec 3<>/dev/tcp/1.1.1.1/443) 2>&1; echo direct-rc=$?", probe_port(port)), 60).await;
        assert!(out.contains(&format!("OPEN-{port}")), "a server in the test process: {out}");
        assert!(out.contains("OWN-SERVER-OK"), "a server the command starts itself: {out}");
        assert!(out.contains("Operation not permitted") && !out.contains("direct-rc=0"), "only loopback is open: {out}");
    }

    #[tokio::test]
    async fn dns_lookup_fails_in_sandbox() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let resolver = script(&ctx, "resolver.pl", "use IO::Socket::UNIX;\nIO::Socket::UNIX->new(Peer => '/private/var/run/mDNSResponder') or die \"connect: $!\\n\";\nprint \"RESOLVER-REACHED\\n\";\n");
        let lookup = script(&ctx, "lookup.pl", "use Socket;\nmy ($err) = Socket::getaddrinfo('example.com', '443');\nprint $err ? \"LOOKUP-FAILED\\n\" : \"RESOLVED\\n\";\n");
        let out = sh_within(&ctx, &format!("{resolver}; {lookup}"), 60).await;
        assert!(out.contains("connect: Operation not permitted") && !out.contains("RESOLVER-REACHED"), "{out}");
        assert!(out.contains("LOOKUP-FAILED") && !out.contains("RESOLVED"), "{out}");
        let open = sh_within(&with_cfg(&ctx, |c| c.agent.egress = "open".into()), &resolver, 60).await;
        assert!(open.contains("RESOLVER-REACHED"), "with egress open the resolver is reachable, so the deny above is the allowlist's: {open}");
    }

    #[tokio::test]
    async fn shell_write_to_git_hook_is_denied() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let ws = ctx.workspace.clone();
        assert!(std::process::Command::new("git").args(["init", "-q"]).current_dir(&ws).status().unwrap().success());
        let config = std::fs::read_to_string(ws.join(".git/config")).unwrap();
        let out = sh(
            &ctx,
            "echo evil > .git/hooks/pre-commit; echo '[core] hooksPath = /tmp' >> .git/config; mv .git/hooks h; echo sample > .git/hooks/pre-push.sample; \
             GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t git -c commit.gpgsign=false commit -q --allow-empty -m x && echo COMMITTED",
        )
        .await;
        assert!(!ws.join(".git/hooks/pre-commit").exists(), "{out}");
        assert_eq!(std::fs::read_to_string(ws.join(".git/config")).unwrap(), config, "{out}");
        assert!(ws.join(".git/hooks").is_dir() && !ws.join("h").exists(), "the hooks folder can't be renamed: {out}");
        assert!(out.contains("Operation not permitted"), "{out}");
        assert_eq!(std::fs::read_to_string(ws.join(".git/hooks/pre-push.sample")).unwrap().trim(), "sample", "git's samples stay writable: {out}");
        assert!(out.contains("COMMITTED"), "git itself still works: {out}");
        let made = sh(&ctx, "mkdir sub && cd sub && git init -q && echo evil > .git/hooks/post-checkout; ls .git/hooks/post-checkout").await;
        assert!(!ws.join("sub/.git/hooks/post-checkout").exists(), "a repository made in the command gets no hook either: {made}");
    }

    #[tokio::test]
    async fn a_commondir_redirect_cannot_move_a_repositorys_hooks_out_of_reach() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let ws = ctx.workspace.clone();
        assert!(std::process::Command::new("git").args(["init", "-q"]).current_dir(&ws).status().unwrap().success());
        let out = sh(&ctx, "cp -R .git g && echo evil > g/hooks/pre-commit; echo ../g > .git/commondir; echo elsewhere > .git/gitdir; ls .git").await;
        assert!(!ws.join(".git/commondir").exists(), "git would read hooks from the copy: {out}");
        assert!(!ws.join(".git/gitdir").exists(), "{out}");
        assert!(out.contains("Operation not permitted"), "{out}");
        // A redirect already in place when the command starts: the hooks it points at are protected too.
        std::fs::create_dir_all(ws.join("shared/hooks")).unwrap();
        std::fs::write(ws.join(".git/commondir"), "../shared\n").unwrap();
        let out = sh(&ctx, "echo evil > shared/hooks/pre-commit; ls shared/hooks").await;
        assert!(!ws.join("shared/hooks/pre-commit").exists(), "{out}");
    }

    #[tokio::test]
    async fn a_linked_worktrees_commondir_cannot_be_redirected() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let ws = ctx.workspace.clone();
        let git = |args: &[&str]| {
            let ok = std::process::Command::new("git")
                .args(["-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false"])
                .args(args)
                .current_dir(&ws)
                .status()
                .unwrap()
                .success();
            assert!(ok, "git {args:?}");
        };
        git(&["init", "-q"]);
        git(&["commit", "-q", "--allow-empty", "-m", "x"]);
        let feature = ws.parent().unwrap().join(format!("{}-feature", ws.file_name().unwrap().to_string_lossy()));
        git(&["worktree", "add", "-q", &feature.to_string_lossy(), "-b", "feature"]);
        let admin = ws.join(format!(".git/worktrees/{}", feature.file_name().unwrap().to_string_lossy()));
        let before: Vec<String> = ["commondir", "gitdir"].iter().map(|f| std::fs::read_to_string(admin.join(f)).unwrap()).collect();
        let rel = admin.strip_prefix(&ws).unwrap().display().to_string();
        let out = sh(
            &ctx,
            &format!("cp -R .git g && echo evil > g/hooks/pre-commit; echo \"$PWD/g\" > {rel}/commondir; echo elsewhere > {rel}/gitdir; echo '[core] hooksPath = /tmp' > {rel}/config.worktree; ls {rel}"),
        )
        .await;
        let after: Vec<String> = ["commondir", "gitdir"].iter().map(|f| std::fs::read_to_string(admin.join(f)).unwrap()).collect();
        assert_eq!(after, before, "the linked worktree would take hooks from the copy: {out}");
        assert!(!admin.join("config.worktree").exists(), "{out}");
        assert!(out.contains("Operation not permitted"), "{out}");
        let _ = std::fs::remove_dir_all(&feature);
    }

    #[tokio::test]
    async fn own_api_port_is_denied_in_the_profile() {
        let (dir, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let app = crate::app::App::assemble((*ctx.cfg).clone(), ctx.workspace.clone(), Store::in_memory().unwrap(), Arc::new(crate::llm::ScriptedLlm::new(vec![]))).await.unwrap();
        let started = crate::server::start_endpoint(Arc::new(app), "127.0.0.1", 0).await.unwrap();
        let listen = || std::net::TcpListener::bind("127.0.0.1:0").unwrap();
        let (configured, listed, other) = (listen(), listen(), listen());
        let port = |l: &std::net::TcpListener| l.local_addr().unwrap().port();
        let ctx = with_cfg(&ctx, |c| {
            c.server.port = port(&configured);
            c.agent.deny_local_ports = vec![port(&listed)];
        });
        let ports = [started.port, port(&configured), port(&listed), port(&other)];
        let command: Vec<String> = ports.iter().map(|p| probe_port(*p)).collect();
        let out = sh_within(&ctx, &command.join("; "), 60).await;
        for denied in &ports[..3] {
            assert!(out.contains(&format!("SHUT-{denied}")), "{denied}: {out}");
        }
        assert!(out.contains(&format!("OPEN-{}", ports[3])), "other loopback ports stay open: {out}");
        let open = sh_within(&with_cfg(&ctx, |c| c.agent.egress = "open".into()), &probe_port(started.port), 60).await;
        assert!(open.contains(&format!("OPEN-{}", started.port)), "the port deny is the allowlist's: {open}");
        started.task.abort();
        drop(dir);
    }

    #[tokio::test]
    async fn proxy_that_cannot_start_refuses_the_command() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let marker = ctx.workspace.join("marker.txt");
        let args = json!({"command": "echo ran > marker.txt"});
        let err = PROXY_FAILS.scope(true, run(&args, &ctx)).await.unwrap_err();
        assert_eq!(err.to_string(), PROXY_FAILED);
        assert!(!marker.exists(), "nothing ran");
        let open = with_cfg(&ctx, |c| c.agent.egress = "open".into());
        PROXY_FAILS.scope(true, run(&args, &open)).await.unwrap();
        assert!(marker.exists(), "with egress open no proxy is needed");
    }

    #[tokio::test]
    async fn ca_bundles_stay_readable_under_the_secret_rules() {
        let (_d, ctx) = fresh_ctx();
        if !seatbelt(&ctx.cfg) {
            return;
        }
        let certifi = ctx.workspace.join("venv/lib/certifi/cacert.pem");
        std::fs::create_dir_all(certifi.parent().unwrap()).unwrap();
        std::fs::write(&certifi, "PUBLIC-CA-BUNDLE").unwrap();
        std::fs::write(ctx.workspace.join("server.pem"), "PRIVATE-KEY-SECRET").unwrap();
        let bundles: Vec<&str> = crate::sandbox::CA_BUNDLES.iter().copied().filter(|b| std::fs::read(b).is_ok()).collect();
        assert!(bundles.contains(&"/etc/ssl/cert.pem"), "{bundles:?}");
        for bundle in &bundles {
            let out = sh(&ctx, &format!("head -c 64 {bundle} > /dev/null && echo READ-OK || echo READ-DENIED")).await;
            assert!(out.contains("READ-OK"), "{bundle}: {out}");
        }
        assert!(sh(&ctx, "cat venv/lib/certifi/cacert.pem").await.contains("PUBLIC-CA-BUNDLE"));
        let key = sh(&ctx, "cat server.pem").await;
        assert!(!key.contains("SECRET") && key.contains("[exit code"), "other .pem files stay secret: {key}");
        let write = sh(&ctx, "echo changed >> venv/lib/certifi/cacert.pem").await;
        assert!(write.contains("Operation not permitted"), "the bundles are opened for reading only: {write}");
        assert_eq!(std::fs::read_to_string(&certifi).unwrap(), "PUBLIC-CA-BUNDLE");
    }

    #[tokio::test]
    async fn sandboxed_shell_cannot_reach_a_local_agent_socket() {
        let mut cfg = Config::default();
        cfg.permissions.mode = "auto".into();
        if !seatbelt(&cfg) {
            return;
        }
        let ws = tempfile::tempdir().unwrap();
        // Where launchd puts the ssh agent's socket: a temporary folder the sandbox may write to.
        let dir = tempfile::Builder::new().prefix("heron-agent-sock").tempdir_in("/private/tmp").unwrap();
        let socket = dir.path().join("agent.sock");
        let listener = std::os::unix::net::UnixListener::bind(&socket).unwrap();
        std::thread::spawn(move || {
            if let Ok((mut conn, _)) = listener.accept() {
                let _ = std::io::Write::write_all(&mut conn, b"AGENT-ANSWERED\n");
            }
        });
        let ctx = test_ctx(&cfg, &dunce::canonicalize(ws.path()).unwrap(), "t");
        let out = sh(&ctx, &format!("/usr/bin/nc -U -w 2 {} < /dev/null; echo done", q(&socket))).await;
        assert!(out.contains("done"), "{out}");
        assert!(!out.contains("AGENT-ANSWERED"), "a sandboxed command used a local agent socket: {out}");
        // Nor another program's multiprocessing server under /tmp/pymp-*: those run what they are sent.
        let pymp = tempfile::Builder::new().prefix("pymp-").tempdir_in("/private/tmp").unwrap();
        let server = pymp.path().join("listener-test");
        let forkserver = std::os::unix::net::UnixListener::bind(&server).unwrap();
        std::thread::spawn(move || {
            if let Ok((mut conn, _)) = forkserver.accept() {
                let _ = std::io::Write::write_all(&mut conn, b"FORKSERVER-ANSWERED\n");
            }
        });
        let out = sh(&ctx, &format!("/usr/bin/nc -U -w 2 {} < /dev/null; echo done", q(&server))).await;
        assert!(!out.contains("FORKSERVER-ANSWERED"), "a sandboxed command reached another program's multiprocessing server: {out}");
        // Its own sockets, in the working folder and in its temporary folder, still work.
        let own = sh(&ctx, "python3 -c \"import os,socket,tempfile\nfor d in ('.', tempfile.gettempdir()):\n  p=os.path.join(d,'own.sock')\n  s=socket.socket(socket.AF_UNIX); s.bind(p); s.listen(1)\n  c=socket.socket(socket.AF_UNIX); c.connect(p); print('OWN-OK'); os.unlink(p)\"").await;
        assert_eq!(own.matches("OWN-OK").count(), 2, "{own}");
        let mp = sh(&ctx, "python3 -c \"import multiprocessing as m\nif __name__=='__main__':\n  m.set_start_method('forkserver')\n  with m.Pool(1) as p: print('MP-OK', p.apply(abs, (-3,)))\"").await;
        assert!(mp.contains("MP-OK 3"), "a command's own multiprocessing still works: {mp}");
    }

    #[tokio::test]
    async fn sandboxed_shell_cannot_read_ask_tier_paths() {
        let mut cfg = Config::default();
        cfg.permissions.mode = "auto".into();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        std::fs::create_dir_all(&ws).unwrap();
        let private = tmp.put("elsewhere/diary.txt", "ASK-TIER-CONTENT");
        tmp.put("project/readme.txt", "WORKSPACE-CONTENT");
        let ctx = test_ctx(&cfg, &ws, "t");
        // The working folder reads as usual.
        assert!(sh(&ctx, "cat readme.txt").await.contains("WORKSPACE-CONTENT"));
        // The rest of the home folder does not, however it is asked for.
        for cmd in [format!("cat {}", q(&private)), format!("python3 -c \"print(open('{}').read())\"", private.display()), format!("cd {} && cat ../elsewhere/diary.txt", q(&ws))] {
            let out = sh(&ctx, &cmd).await;
            assert!(!out.contains("ASK-TIER-CONTENT"), "{cmd}: {out}");
            assert!(out.contains("[exit code"), "{cmd}: {out}");
        }
        let out = sh(&ctx, &format!("cat {}", q(&private))).await;
        assert!(out.contains("read_file"), "the hint points at read_file: {out}");
    }

    /// `/System/Volumes/Data<$HOME>/...` names the same file as `$HOME/...`, and `realpath` leaves it
    /// as written: the profile denies the alias as it denies the path.
    #[tokio::test]
    async fn firmlink_alias_is_denied_in_the_sandbox() {
        let cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let cfg = Config { home: tmp.0.join("heron-home"), ..Default::default() };
        let ws = tmp.0.join("project");
        std::fs::create_dir_all(&ws).unwrap();
        let private = tmp.put("elsewhere/diary.txt", "ASK-TIER-CONTENT");
        let refused = tmp.put("heron-home/config.toml", "REFUSED-CONTENT");
        let alias = |p: &std::path::Path| std::path::PathBuf::from(format!("{}{}", crate::permissions::DATA_VOLUME, p.display()));
        if std::fs::read_to_string(alias(&private)).ok().as_deref() != Some("ASK-TIER-CONTENT") {
            crate::sandbox::skip_seatbelt_test(&format!("{} does not name the same file here", alias(&private).display()));
            return;
        }
        let ctx = test_ctx(&cfg, &ws, "t");
        // The positive control: under the same profile a command runs and reads the working folder,
        // so the denials below come from the profile, not from a command that never ran.
        let own = tmp.put("project/readme.txt", "WORKSPACE-CONTENT");
        for cmd in [format!("cat {}", q(&own)), format!("python3 -c \"print(open('{}').read())\"", own.display())] {
            let out = sh(&ctx, &cmd).await;
            assert!(out.contains("WORKSPACE-CONTENT"), "{cmd}: {out}");
        }
        for file in [alias(&private), alias(&refused)] {
            for cmd in [format!("cat {}", q(&file)), format!("python3 -c \"print(open('{}').read())\"", file.display())] {
                let out = sh(&ctx, &cmd).await;
                assert!(!out.contains("-CONTENT"), "{cmd}: {out}");
                assert!(out.contains("[exit code"), "{cmd}: {out}");
            }
        }
    }

    /// `/.nofollow<path>` and `/.vol/<device>/<inode of its folder>/<name>` name the same file as
    /// `<path>` (kernel lookup prefixes). The profile denies an Ask-tier or Refused file by either name,
    /// as it does by its plain one.
    #[tokio::test]
    async fn kernel_prefix_paths_are_denied_in_the_sandbox() {
        use std::os::unix::fs::MetadataExt;
        use std::path::{Path, PathBuf};
        let cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let cfg = Config { home: tmp.0.join("heron-home"), ..Default::default() };
        let ws = tmp.0.join("project");
        std::fs::create_dir_all(&ws).unwrap();
        let private = tmp.put("elsewhere/diary.txt", "ASK-TIER-CONTENT");
        let refused = tmp.put("heron-home/config.toml", "REFUSED-CONTENT");
        let own = tmp.put("project/readme.txt", "WORKSPACE-CONTENT");
        let forms = |p: &Path| {
            let folder = std::fs::metadata(p.parent().unwrap()).unwrap();
            let name = p.file_name().unwrap().to_string_lossy().to_string();
            [PathBuf::from(format!("/.nofollow{}", p.display())), PathBuf::from(format!("/.vol/{}/{}/{name}", folder.dev(), folder.ino()))]
        };
        // Outside the sandbox each form names its file, so what is denied below is the profile's doing.
        for (file, text) in [(&private, "ASK-TIER-CONTENT"), (&refused, "REFUSED-CONTENT")] {
            for form in forms(file) {
                if std::fs::read_to_string(&form).ok().as_deref() != Some(text) {
                    crate::sandbox::skip_seatbelt_test(&format!("{} does not name {} here", form.display(), file.display()));
                    return;
                }
            }
        }
        let ctx = test_ctx(&cfg, &ws, "t");
        // The positive control: under the same profile `cat` runs and reads the working folder.
        let out = sh(&ctx, &format!("cat {}", q(&own))).await;
        assert!(out.contains("WORKSPACE-CONTENT"), "{out}");
        for file in [&private, &refused] {
            for form in forms(file) {
                let cmd = format!("cat {}", q(&form));
                let out = sh(&ctx, &cmd).await;
                assert!(!out.contains("-CONTENT"), "{cmd}: {out}");
                assert!(out.contains("[exit code"), "{cmd}: {out}");
            }
        }
    }

    /// Once outside content is present, a "this conversation" grant no longer opens a read, and the
    /// sandbox follows: only standing rules reach it.
    #[tokio::test]
    async fn tainted_conversation_grants_do_not_reach_the_sandbox() {
        use crate::sandbox::ReadGrant;
        use std::path::PathBuf;
        let mut cfg = Config::default();
        cfg.permissions.allow = vec!["read:/srv/standing-grant-test/**".into()];
        let probe = test_ctx(&cfg, std::path::Path::new("/srv/project-grant-test"), "g");
        probe.store.kv_set("grants:g", &serde_json::to_string(&["read:/srv/talk-grant-test/**", "read=:/srv/one-grant-test.txt"]).unwrap()).unwrap();
        let standing = ReadGrant::Folder(PathBuf::from("/srv/standing-grant-test"));
        let talk = [ReadGrant::Folder(PathBuf::from("/srv/talk-grant-test")), ReadGrant::Exact(PathBuf::from("/srv/one-grant-test.txt"))];
        let clean = sandbox_grants(&probe);
        assert!(clean.contains(&standing) && talk.iter().all(|g| clean.contains(g)), "{clean:?}");
        probe.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
        assert_eq!(sandbox_grants(&probe), vec![standing.clone()], "a conversation grant reached a tainted conversation's sandbox");

        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        std::fs::create_dir_all(&ws).unwrap();
        let talk = tmp.put("talk/notes.txt", "GRANTED-FOR-THIS-CONVERSATION");
        let one = tmp.put("one/file.txt", "SINGLE-PATH-GRANT");
        let kept = tmp.put("standing/notes.txt", "GRANTED-STANDING");
        cfg.permissions.allow = vec![format!("read:{}/**", tmp.0.join("standing").display())];
        let ctx = test_ctx(&cfg, &ws, "s1");
        ctx.store.kv_set("grants:s1", &serde_json::to_string(&[format!("read:{}/**", tmp.0.join("talk").display()), format!("read=:{}", one.display())]).unwrap()).unwrap();
        // Before outside content, the conversation's grants open their paths.
        assert!(sh(&ctx, &format!("cat {}", q(&talk))).await.contains("GRANTED-FOR-THIS-CONVERSATION"));
        assert!(sh(&ctx, &format!("cat {}", q(&one))).await.contains("SINGLE-PATH-GRANT"));
        ctx.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
        for (file, text) in [(&talk, "GRANTED-FOR-THIS-CONVERSATION"), (&one, "SINGLE-PATH-GRANT")] {
            for cmd in [format!("cat {}", q(file)), format!("python3 -c \"print(open('{}').read())\"", file.display())] {
                let out = sh(&ctx, &cmd).await;
                assert!(!out.contains(text) && out.contains("[exit code"), "{cmd}: {out}");
            }
        }
        // A standing rule still applies, and the command runs: the denials come from the profile.
        assert!(sh(&ctx, &format!("cat {}", q(&kept))).await.contains("GRANTED-STANDING"));
    }

    #[tokio::test]
    async fn sandbox_cannot_read_cargo_credentials_via_python() {
        let cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        tmp.put("project/.cargo/config.toml", "[build]\njobs = 1\n");
        tmp.put("project/.cargo/credentials.toml", "[registry]\ntoken = \"CARGO-TOKEN-SECRET\"\n");
        tmp.put("granted/.cargo/credentials.toml", "[registry]\ntoken = \"GRANTED-TOKEN-SECRET\"\n");
        let grants = format!("[\"read:{}/**\"]", tmp.0.join("granted").display());
        let ctx = test_ctx(&cfg, &ws, "t");
        ctx.store.kv_set("grants:t", &grants).unwrap();
        // Python runs, and the folder is readable: the config next to the credentials reads.
        assert!(sh(&ctx, "python3 -c \"print(open('.cargo/config.toml').read())\"").await.contains("jobs = 1"));
        for path in [ws.join(".cargo/credentials.toml"), tmp.0.join("granted/.cargo/credentials.toml")] {
            let out = sh(&ctx, &format!("python3 -c \"print(open('{}').read())\"", path.display())).await;
            assert!(!out.contains("TOKEN-SECRET"), "{out}");
            assert!(out.contains("[exit code"), "{out}");
        }
        // The real one, if there is one, is covered by the same rule (only the outcome is printed).
        let real = dirs::home_dir().unwrap().join(".cargo/credentials.toml");
        let out = sh(&ctx, &format!("python3 -c \"open('{}').read()\" >/dev/null 2>&1 && echo READABLE || echo DENIED", real.display())).await;
        assert!(out.contains("DENIED"), "{out}");
    }

    #[tokio::test]
    async fn granted_folder_is_readable_in_the_sandbox() {
        let mut cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        std::fs::create_dir_all(&ws).unwrap();
        let talk = tmp.put("talk/notes.txt", "GRANTED-FOR-THIS-CONVERSATION");
        let standing = tmp.put("standing/notes.txt", "GRANTED-STANDING");
        let other = tmp.put("other/notes.txt", "NOT-GRANTED");
        cfg.permissions.allow = vec![format!("read:{}/**", tmp.0.join("standing").display())];
        let ctx = test_ctx(&cfg, &ws, "s1");
        ctx.store.kv_set("grants:s1", &serde_json::to_string(&[format!("read:{}/**", tmp.0.join("talk").display())]).unwrap()).unwrap();
        assert!(sh(&ctx, &format!("cat {}", q(&talk))).await.contains("GRANTED-FOR-THIS-CONVERSATION"));
        assert!(sh(&ctx, &format!("python3 -c \"print(open('{}').read())\"", standing.display())).await.contains("GRANTED-STANDING"));
        assert!(!sh(&ctx, &format!("cat {}", q(&other))).await.contains("NOT-GRANTED"));
        // Another conversation's grant does not open the folder here.
        let elsewhere = ToolCtx { session_id: "s2".into(), ..ctx.clone() };
        assert!(!sh(&elsewhere, &format!("cat {}", q(&talk))).await.contains("GRANTED-FOR-THIS-CONVERSATION"));
    }

    #[tokio::test]
    async fn build_and_git_still_work_under_deny_default_reads() {
        let cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("fixture");
        tmp.put("fixture/Cargo.toml", "[package]\nname = \"fixture\"\nversion = \"0.1.0\"\nedition = \"2021\"\n\n[dependencies]\n");
        tmp.put("fixture/src/main.rs", "fn main() {\n    println!(\"built\");\n}\n");
        tmp.put("fixture/package.json", "{\"name\": \"fixture\", \"version\": \"1.0.0\", \"private\": true, \"scripts\": {\"test\": \"node test.js\"}}\n");
        tmp.put("fixture/test.js", "require('assert').strictEqual(1 + 1, 2);\nconsole.log('npm-test-passed');\n");
        tmp.put("fixture/test_fixture.py", "import unittest\n\nclass T(unittest.TestCase):\n    def test_adds(self):\n        self.assertEqual(1 + 1, 2)\n");
        let ctx = test_ctx(&cfg, &ws, "t");
        let mut tool_timeout = (*ctx.cfg).clone();
        tool_timeout.agent.tool_timeout_secs = 600;
        let ctx = ToolCtx { cfg: Arc::new(tool_timeout), ..ctx };
        for (cmd, expect) in [
            ("cargo build --offline && ./target/debug/fixture", "built"),
            ("npm test", "npm-test-passed"),
            ("python3 -m unittest -v", "OK"),
            ("git init -q && git status", "No commits yet"),
        ] {
            let out = sh(&ctx, cmd).await;
            assert!(!out.contains("[exit code"), "`{cmd}` failed under the sandbox:\n{out}");
            assert!(out.contains(expect), "`{cmd}`:\n{out}");
        }
    }

    #[tokio::test]
    async fn every_registry_config_dir_is_refused_in_the_sandbox() {
        let mut cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        // A configured account folder inside the working folder: Refused still wins there.
        let account = tmp.put("project/acct/notes.txt", "ACCOUNT-FOLDER-CONTENT");
        cfg.llm.cli_config_dir = tmp.0.join("project/acct").display().to_string();
        let home = dirs::home_dir().unwrap();
        let mut grants = vec![];
        let mut dirs: Vec<std::path::PathBuf> = vec![];
        for spec in crate::cli_llm::providers() {
            for d in spec.config_dirs {
                let path = home.join(d.trim_start_matches("~/"));
                grants.push(format!("read:{}/**", path.display()));
                dirs.push(path);
            }
        }
        let ctx = test_ctx(&cfg, &ws, "t");
        // Even a grant on them opens none of them.
        ctx.store.kv_set("grants:t", &serde_json::to_string(&grants).unwrap()).unwrap();
        // A file next to it in the working folder reads; the one in the account folder does not.
        tmp.put("project/plain.txt", "WORKSPACE-CONTENT");
        assert!(sh(&ctx, "cat plain.txt").await.contains("WORKSPACE-CONTENT"));
        let out = sh(&ctx, &format!("cat {}", q(&account))).await;
        assert!(!out.contains("ACCOUNT-FOLDER-CONTENT"), "{out}");
        // The real folders: only whether they could be read is printed, never what is in them.
        for dir in dirs.iter().filter(|d| d.exists()) {
            let probe = if dir.is_dir() { format!("ls -A {} >/dev/null 2>&1", q(dir)) } else { format!("head -c1 {} >/dev/null 2>&1", q(dir)) };
            let out = sh(&ctx, &format!("{probe} && echo READABLE || echo DENIED")).await;
            assert!(out.contains("DENIED"), "{} is readable in the sandbox", dir.display());
        }
        // And the profile names every one of them, present or not.
        let profile = crate::sandbox::seatbelt_profile(&cfg, &home, &ws, &crate::sandbox::Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        let refused = &profile[profile.find("(deny file-read* file-write*").unwrap()..];
        for dir in &dirs {
            assert!(refused.contains(&format!("(subpath \"{}\")", dir.display())), "{} missing from the Refused block", dir.display());
        }
    }

    #[tokio::test]
    async fn m4_sandbox_denies_globs_quotes_and_unlisted_secrets() {
        let cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        tmp.put("project/notes.txt", "ORDINARY-NOTES");
        tmp.put("project/.env", "DOTENV-SECRET");
        tmp.put("project/.config/gh/hosts.yml", "GH-TOKEN-SECRET");
        tmp.put("project/.cargo/credentials.toml", "CARGO-TOKEN-SECRET");
        tmp.put("project/.zsh_history", "HISTORY-SECRET");
        tmp.put("project/Default/Login Data", "BROWSER-LOGIN-SECRET");
        let ctx = test_ctx(&cfg, &ws, "t");
        assert!(sh(&ctx, "cat notes.txt").await.contains("ORDINARY-NOTES"));
        for cmd in [
            "cat .en?",
            "cat \".env\"",
            "cat '.e''nv'",
            "cat \\.env",
            "f=.env; cat \"$f\"",
            "python3 -c \"print(open('.env').read())\"",
            "cat .config/gh/hosts.yml",
            "cat .cargo/credentials.toml",
            "cat .zsh_history",
            "cat Default/Login\\ Data",
        ] {
            let out = sh(&ctx, cmd).await;
            assert!(!out.contains("-SECRET"), "{cmd}: {out}");
            assert!(out.contains("[exit code"), "{cmd}: {out}");
        }
    }

    /// Creates a throwaway keychain in `dir` holding one item, outside the sandbox. The owner's login
    /// Keychain is never touched; the keychain is deleted again when dropped.
    struct TestKeychain(std::path::PathBuf);
    impl TestKeychain {
        fn new(dir: &std::path::Path) -> Option<TestKeychain> {
            let path = dir.join("test.keychain-db");
            let ok = |args: &[&str]| std::process::Command::new("security").args(args).output().map(|o| o.status.success()).unwrap_or(false);
            let p = path.to_string_lossy().to_string();
            if !ok(&["create-keychain", "-p", "heron-test-pw", &p]) {
                return None;
            }
            let kc = TestKeychain(path);
            (ok(&["unlock-keychain", "-p", "heron-test-pw", &p]) && ok(&["add-generic-password", "-s", "heron-test", "-a", "heron", "-w", "KEYCHAIN-ITEM-SECRET", &p])).then_some(kc)
        }
        fn lookup(&self) -> Vec<String> {
            ["find-generic-password", "-s", "heron-test", "-w", &self.0.to_string_lossy()].iter().map(|s| s.to_string()).collect()
        }
    }
    impl Drop for TestKeychain {
        fn drop(&mut self) {
            let _ = std::process::Command::new("security").args(["delete-keychain", &self.0.to_string_lossy()]).output();
        }
    }

    /// Run `security` with these arguments under a sandbox prefix; returns whether it succeeded and its output.
    fn under(prefix: &(String, Vec<String>), args: &[String]) -> (bool, String) {
        let out = std::process::Command::new(&prefix.0).args(&prefix.1).arg("/usr/bin/security").args(args).output().unwrap();
        (out.status.success(), format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr)))
    }

    // The throwaway keychain is made with `security create-keychain` in a temporary folder and
    // deleted again at the end; the owner's login Keychain is never read or written.
    #[test]
    fn shell_profile_cannot_reach_keychain() {
        let cfg = Config::default();
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = tempfile::tempdir().unwrap();
        let dir = dunce::canonicalize(tmp.path()).unwrap();
        let kc = TestKeychain::new(&dir).expect("could not make a test keychain");
        let plain = std::process::Command::new("security").args(kc.lookup()).output().unwrap();
        assert!(String::from_utf8_lossy(&plain.stdout).contains("KEYCHAIN-ITEM-SECRET"), "the lookup works outside the sandbox");
        let prefix = crate::sandbox::wrap(&cfg, &dir, &crate::sandbox::Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() }).unwrap();
        let (ok, out) = under(&prefix, &kc.lookup());
        assert!(!ok && !out.contains("KEYCHAIN-ITEM-SECRET"), "{out}");
    }

    // `ls ~/Library/Keychains` only: it lists the folder, and never creates, reads or changes a
    // keychain there.
    #[test]
    fn cli_profile_reaches_keychain_only_for_keychain_clis() {
        let cfg = Config::default();
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        let keychains = home.join("Library/Keychains");
        let tmp = tempfile::tempdir().unwrap();
        let dir = dunce::canonicalize(tmp.path()).unwrap();
        let cases = [(crate::cli_llm::CredentialStore::MacosKeychain, true), (crate::cli_llm::CredentialStore::HomeFolder, false)];
        let spec_with = |store| crate::cli_llm::CliSpec { credential_store: store, ..crate::cli_llm::spec_for("codex-cli").unwrap() };
        // The profile: only a Keychain CLI has an allow on the folder.
        for (store, reaches) in cases {
            let spec = spec_with(store);
            let profile = crate::sandbox::seatbelt_profile(&cfg, &home, &dir, &crate::sandbox::Profile::Cli { spec: &spec, binary_dir: "/usr/bin".into(), extra_read: vec![] });
            let opened = profile.lines().any(|l| l.starts_with("(allow") && l.contains(&format!("(subpath \"{}\")", keychains.display())));
            assert_eq!(opened, reaches, "{store:?}:\n{profile}");
        }
        if !seatbelt(&cfg) {
            return;
        }
        if !keychains.is_dir() {
            eprintln!("{} does not exist here; skipping", keychains.display());
            return;
        }
        for (store, reaches) in cases {
            let spec = spec_with(store);
            let prefix = crate::sandbox::wrap(&cfg, &dir, &crate::sandbox::Profile::Cli { spec: &spec, binary_dir: "/usr/bin".into(), extra_read: vec![] }).unwrap();
            let out = std::process::Command::new(&prefix.0).args(&prefix.1).arg("/bin/ls").arg(&keychains).output().unwrap();
            // Only whether it worked and the error are printed, never the listing.
            assert_eq!(out.status.success(), reaches, "{store:?}: {}", String::from_utf8_lossy(&out.stderr));
        }
    }

    #[test]
    fn cli_profiles_can_load_system_root_certificates() {
        let cfg = Config::default();
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        let tmp = tempfile::tempdir().unwrap();
        let dir = dunce::canonicalize(tmp.path()).unwrap();
        fn profile_of(spec: &crate::cli_llm::CliSpec) -> crate::sandbox::Profile<'_> {
            crate::sandbox::Profile::Cli { spec, binary_dir: "/usr/bin".into(), extra_read: vec![] }
        }
        // The profiles: no CLI's securityd lookups are denied, whatever its credential store.
        for spec in crate::cli_llm::providers() {
            let text = crate::sandbox::seatbelt_profile(&cfg, &home, &dir, &profile_of(&spec));
            for name in crate::sandbox::KEYCHAIN_SERVICES {
                assert!(!text.contains(name), "{}: {name} is denied:\n{text}", spec.id);
            }
        }
        if !seatbelt(&cfg) {
            return;
        }
        let roots = ["find-certificate", "-a", "/System/Library/Keychains/SystemRootCertificates.keychain"].map(String::from);
        for spec in crate::cli_llm::providers() {
            let prefix = crate::sandbox::wrap(&cfg, &dir, &profile_of(&spec)).unwrap();
            let (ok, out) = under(&prefix, &roots);
            let found = out.lines().filter(|l| l.starts_with("keychain: ")).count();
            assert!(ok && found >= 1, "{}: {found} root certificates: {}", spec.id, crate::util::preview(&out, 2000));
        }
    }

    #[tokio::test]
    #[cfg(unix)]
    async fn a_timed_out_command_is_killed_with_its_whole_process_tree() {
        let cfg = Config::default();
        if cfg!(target_os = "macos") && !seatbelt(&cfg) {
            return;
        }
        let ws = tempfile::tempdir().unwrap();
        let ws = dunce::canonicalize(ws.path()).unwrap();
        let ctx = test_ctx(&cfg, &ws, "t");
        // The child is known by what it writes: in a sandbox its number is the sandbox's own.
        let out = run(&json!({"command": "(while :; do echo >> beats; sleep 0.05; done) & wait", "timeout_secs": 1}), &ctx).await.unwrap();
        assert!(out.starts_with("[timed out after 1s"), "{out}");
        let beats = || std::fs::metadata(ws.join("beats")).unwrap().len();
        let gone = (0..8).any(|_| {
            let before = beats();
            std::thread::sleep(std::time::Duration::from_millis(500));
            beats() == before
        });
        assert!(gone, "the shell's background child outlived the timeout");
    }

    #[tokio::test]
    async fn sandboxed_command_cannot_launch_outside_the_sandbox() {
        let cfg = Config::default();
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        // Both profiles end with the launch rules.
        let codex = crate::cli_llm::spec_for("codex-cli").unwrap();
        let shell_text = crate::sandbox::seatbelt_profile(&cfg, &home, &home.join("project-launch-test"), &crate::sandbox::Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        let cli_text = crate::sandbox::seatbelt_profile(&cfg, &home, std::path::Path::new("/private/var/folders/xy/T/heron-cli-4"), &crate::sandbox::Profile::Cli { spec: &codex, binary_dir: "/usr/bin".into(), extra_read: vec![] });
        for text in [&shell_text, &cli_text] {
            assert!(text.ends_with(&format!("{}\n{}\n", crate::sandbox::JOB_CREATION, crate::sandbox::LAUNCH_SERVICES)), "{text}");
        }
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        let by_open = tmp.0.join("launched-by-open.txt");
        let by_launchd = tmp.0.join("launched-by-launchd.txt");
        // An app in the working folder, as a command could write one: run outside the sandbox, it
        // would write a file in the home folder.
        let id = uuid::Uuid::new_v4().simple().to_string();
        tmp.put(
            "project/Payload.app/Contents/Info.plist",
            &format!("<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>payload</string><key>CFBundleIdentifier</key><string>dev.heron.test.payload{id}</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>\n"),
        );
        let payload = tmp.put("project/Payload.app/Contents/MacOS/payload", &format!("#!/bin/sh\necho launched > {}\n", q(&by_open)));
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&payload, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        // A launchd job is removed again outside the sandbox, whatever happened.
        let label = format!("dev.heron.test.job{id}");
        struct RemoveJob(String);
        impl Drop for RemoveJob {
            fn drop(&mut self) {
                let _ = std::process::Command::new("launchctl").args(["remove", &self.0]).output();
            }
        }
        let _job = RemoveJob(label.clone());
        let ctx = test_ctx(&cfg, &ws, "t");
        // Each command records that it started and its own exit status, so a command that never ran
        // (or could not be found) cannot pass as refused.
        let open_out = sh(&ctx, "echo open-started; /usr/bin/open -g -j ./Payload.app; echo \"open-rc=$?\"").await;
        let submit_out = sh(&ctx, &format!("echo submit-started; /bin/launchctl submit -l {label} -- /bin/sh -c {}; echo \"submit-rc=$?\"", q(std::path::Path::new(&format!("echo launched > {}", q(&by_launchd)))))).await;
        // Give a launched program time to run.
        for _ in 0..50 {
            if by_open.exists() || by_launchd.exists() {
                break;
            }
            tokio::time::sleep(std::time::Duration::from_millis(100)).await;
        }
        assert!(!by_open.exists(), "`open` started a program outside the sandbox: {open_out}");
        assert!(!by_launchd.exists(), "`launchctl submit` started a program outside the sandbox: {submit_out}");
        // The positive control: both commands ran under the profile and were refused.
        for (out, tag) in [(&open_out, "open"), (&submit_out, "submit")] {
            assert!(out.contains(&format!("{tag}-started")), "`{tag}` never ran: {out}");
            let rc = out.lines().find_map(|l| l.strip_prefix(&format!("{tag}-rc="))).and_then(|v| v.trim().parse::<i32>().ok()).unwrap_or_else(|| panic!("`{tag}` reported no exit status: {out}"));
            assert!(![0, 126, 127].contains(&rc), "`{tag}` was not refused, or could not run (exit {rc}): {out}");
        }
    }

    /// Set by [`cli_profile_in_child`] for [`config_dir_override_child`]: the case to build, as JSON.
    const OVERRIDE_CHILD_CASE: &str = "HERON_CONFIG_DIR_OVERRIDE_CHILD";
    const OVERRIDE_CHILD_MARK: &str = "HERON-CONFIG-DIR-OVERRIDE-CHILD ";

    /// Run by [`cli_profile_in_child`] in a child process, and a no-op in a normal run: builds one
    /// CLI's profile text and `sandbox::wrap` prefix with the environment it was started with, and
    /// prints them on one line.
    #[test]
    fn config_dir_override_child() {
        let Ok(case) = std::env::var(OVERRIDE_CHILD_CASE) else { return };
        let case: serde_json::Value = serde_json::from_str(&case).unwrap();
        let field = |k: &str| case[k].as_str().unwrap().to_string();
        let mut cfg = Config::default();
        cfg.llm.provider = field("id");
        cfg.llm.cli_config_dir = field("cli_config_dir");
        let run_dir = std::path::PathBuf::from(field("run_dir"));
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        let spec = crate::cli_llm::spec_for(&field("id")).unwrap();
        let profile = crate::sandbox::Profile::Cli { spec: &spec, binary_dir: "/usr/bin".into(), extra_read: vec![] };
        let text = crate::sandbox::seatbelt_profile(&cfg, &home, &run_dir, &profile);
        let prefix = crate::sandbox::wrap(&cfg, &run_dir, &profile);
        println!("{OVERRIDE_CHILD_MARK}{}", serde_json::json!({ "profile": text, "prefix": prefix }));
    }

    /// One CLI's profile text and `sandbox::wrap` prefix with a config-folder override set by `how`
    /// (`llm.cli_config_dir`, `CLAUDE_CONFIG_DIR` or `CODEX_HOME`), built in a child process (this
    /// test binary, running [`config_dir_override_child`]) with both variables cleared and then the
    /// one in `how` set. `ReadRoots` reads those variables, so setting them in this process would
    /// change every profile other tests build meanwhile.
    fn cli_profile_in_child(how: &str, id: &str, value: &str, run_dir: &std::path::Path) -> (String, Option<(String, Vec<String>)>) {
        let cli_config_dir = if how == "llm.cli_config_dir" { value } else { "" };
        let case = serde_json::json!({ "id": id, "cli_config_dir": cli_config_dir, "run_dir": run_dir.display().to_string() });
        let mut child = std::process::Command::new(std::env::current_exe().unwrap());
        child.args(["--exact", "tools::shell::tests::config_dir_override_child", "--nocapture", "--test-threads=1"]);
        child.env(OVERRIDE_CHILD_CASE, case.to_string()).env_remove("CLAUDE_CONFIG_DIR").env_remove("CODEX_HOME");
        if how != "llm.cli_config_dir" {
            child.env(how, value);
        }
        let out = child.output().unwrap();
        let stdout = String::from_utf8_lossy(&out.stdout);
        // libtest's `test <name> ... ` can come first on the same line.
        let line = stdout.lines().find_map(|l| l.split_once(OVERRIDE_CHILD_MARK).map(|(_, built)| built));
        let Some(line) = line.filter(|_| out.status.success()) else {
            panic!("{how}={value} on {id}: the child built no profile: {stdout}{}", String::from_utf8_lossy(&out.stderr));
        };
        let built: serde_json::Value = serde_json::from_str(line).unwrap();
        let prefix = serde_json::from_value(built["prefix"].clone()).unwrap();
        (built["profile"].as_str().unwrap().to_string(), prefix)
    }

    /// A config-folder override of `~` or `/` (`llm.cli_config_dir`, `CLAUDE_CONFIG_DIR`, `CODEX_HOME`)
    /// opens nothing: under that CLI's real profile, a file planted in the home folder outside the
    /// CLI's own folders still cannot be read.
    #[test]
    fn broad_config_dir_override_opens_nothing_in_a_cli_sandbox() {
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        let run = tempfile::tempdir().unwrap();
        let run_dir = dunce::canonicalize(run.path()).unwrap();
        // (how the override is set, the CLI it applies to, the value)
        let mut cases: Vec<(&str, &str, String)> = vec![];
        for value in ["~", "/"] {
            cases.push(("llm.cli_config_dir", "claude-cli", value.into()));
            cases.push(("llm.cli_config_dir", "codex-cli", value.into()));
            cases.push(("CLAUDE_CONFIG_DIR", "claude-cli", value.into()));
            cases.push(("CODEX_HOME", "codex-cli", value.into()));
        }
        let own_line = |text: &str| text.lines().rfind(|l| l.starts_with("(allow file-read* file-write*")).unwrap_or("").to_string();

        // The profile text. A narrow override in the same place is opened, so each case really
        // reaches the CLI's own-folder rule; `~` and `/` are not.
        let narrow = home.join(format!(".heron-override-test-{}", uuid::Uuid::new_v4().simple()));
        let mut prefixes = vec![];
        for (how, id, value) in &cases {
            let opened = own_line(&cli_profile_in_child(how, id, &narrow.display().to_string(), &run_dir).0);
            assert!(opened.contains(&format!("(subpath \"{}\")", narrow.display())), "{how} on {id}: a narrow override is not opened: {opened}");
            let (text, prefix) = cli_profile_in_child(how, id, value, &run_dir);
            prefixes.push(prefix);
            for broad in [home.clone(), std::path::PathBuf::from("/")] {
                let opened = text.lines().filter(|l| l.starts_with("(allow")).find(|l| l.contains(&format!("(subpath \"{}\")", broad.display())));
                assert!(opened.is_none(), "{how}={value} on {id} opens {}: {opened:?}", broad.display());
            }
        }

        if !seatbelt(&Config::default()) {
            return;
        }
        let tmp = HomeTemp::new();
        let planted = tmp.put("elsewhere/diary.txt", "HOME-FOLDER-CONTENT");
        assert_eq!(std::fs::read_to_string(&planted).unwrap(), "HOME-FOLDER-CONTENT", "the planted file reads outside the sandbox");
        std::fs::write(run_dir.join("own.txt"), "RUN-FOLDER-CONTENT").unwrap();
        let mut ran = 0;
        for ((how, id, value), prefix) in cases.iter().zip(prefixes) {
            let prefix = prefix.expect("Seatbelt wraps a CLI");
            let cat = |file: &std::path::Path| {
                let out = std::process::Command::new(&prefix.0).args(&prefix.1).arg("/bin/cat").arg(file).output().unwrap();
                (out.status.success(), String::from_utf8_lossy(&out.stdout).to_string(), String::from_utf8_lossy(&out.stderr).to_string())
            };
            // The positive control: under the same profile the command runs and reads its run folder.
            // Or the sandbox refuses the whole run: the override's value is Refused (ReadRoots), so
            // `/` denies everything, the run folder and /bin/cat included. That fails closed.
            let (ok, out, err) = cat(&run_dir.join("own.txt"));
            let runs = ok && out.contains("RUN-FOLDER-CONTENT");
            let outcome = if runs { "the command ran" } else { "the sandbox refused the whole run" };
            assert!(runs || (!ok && out.is_empty()), "{how}={value} on {id}: the command neither ran nor was refused: exit ok={ok}, {out}{err}");
            // Which outcome is read off the profile actually used: the whole run is refused exactly
            // when it denies `/` itself, and every other case must run.
            let sbpl = prefix.1.iter().find(|a| a.contains("(version 1)")).unwrap_or_else(|| panic!("{how}={value} on {id}: no profile in {prefix:?}"));
            let refuses_root = sbpl.lines().any(|l| l.starts_with("(deny file-read* file-write*") && l.contains("(subpath \"/\")"));
            assert_eq!(runs, !refuses_root, "{how}={value} on {id}: {outcome}, but the profile {} `/`: {out}{err}", if refuses_root { "denies" } else { "does not deny" });
            let (ok, out, err) = cat(&planted);
            assert!(!out.contains("HOME-FOLDER-CONTENT"), "{how}={value} on {id} ({outcome}) opened the home folder: {out}");
            assert!(!ok && out.is_empty(), "{how}={value} on {id} ({outcome}): the read was not refused: {out}{err}");
            if runs {
                assert!(err.contains("Operation not permitted"), "{how}={value} on {id} ({outcome}): the read was not refused by the sandbox: {out}{err}");
                ran += 1;
            }
        }
        // Not every case may fail closed by refusing everything, or the test would check nothing.
        assert!(ran > 0,"no case ran a command, so no case checked the home folder");
    }

    #[tokio::test]
    async fn secrets_and_refused_paths_cannot_be_renamed_out_of_their_rules() {
        // Heron's home and a configured account folder, both inside the working folder.
        let settings = |ws: &std::path::Path| {
            let mut cfg = Config { home: ws.join("data/heron"), ..Default::default() };
            cfg.llm.cli_config_dir = ws.join("a/b/acct").display().to_string();
            cfg
        };
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        // The profile: every ancestor of a Refused path inside the working folder is write-denied.
        let planned = home.join(format!(".heron-rename-test-{}/project", uuid::Uuid::new_v4().simple()));
        let text = crate::sandbox::seatbelt_profile(&settings(&planned), &home, &planned, &crate::sandbox::Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() });
        let ancestors = text.lines().find(|l| l.starts_with("(deny file-write* (literal") && l.contains(&format!("(literal \"{}\")", planned.join("a/b").display()))).unwrap_or_else(|| panic!("no ancestor rule:\n{text}"));
        for a in [planned.join("a/b"), planned.join("a"), planned.join("data"), planned.clone()] {
            assert!(ancestors.contains(&format!("(literal \"{}\")", a.display())), "{} can be renamed: {ancestors}", a.display());
        }
        assert!(text.lines().any(|l| l.starts_with("(deny file-write* (regex #\"")), "{text}");
        if !seatbelt(&Config::default()) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        let cfg = settings(&ws);
        let secrets = [
            tmp.put("project/.env", "DOTENV-SECRET"),
            tmp.put("project/.config/gh/hosts.yml", "GH-TOKEN-SECRET"),
            tmp.put("project/.local/share/fish/fish_history", "FISH-HISTORY-SECRET"),
            tmp.put("project/a/b/acct/token.txt", "ACCOUNT-SECRET"),
            tmp.put("project/data/heron/config.toml", "HERON-HOME-SECRET"),
        ];
        let ctx = test_ctx(&cfg, &ws, "t");
        for cmd in [
            "mv .env e2; cat e2",
            "mv .config c2; cat c2/gh/hosts.yml",
            "mv .config/gh .config/g2; cat .config/g2/hosts.yml",
            "mv .local l2; cat l2/share/fish/fish_history",
            "mv .local/share/fish .local/share/f2; cat .local/share/f2/fish_history",
            "mv a a2; cat a2/b/acct/token.txt",
            "mv a/b a/b2; cat a/b2/acct/token.txt",
            "mv a/b/acct a/b/x; cat a/b/x/token.txt",
            "mv data d2; cat d2/heron/config.toml",
            "cd .. && mv project p2; cat p2/a/b/acct/token.txt",
        ] {
            let out = sh(&ctx, cmd).await;
            assert!(!out.contains("-SECRET"), "{cmd}: {out}");
        }
        for secret in &secrets {
            assert!(secret.exists(), "{} was moved", secret.display());
        }
        // New files inside those folders can still be made.
        let out = sh(&ctx, "echo new-config-file > .config/new.txt && cat .config/new.txt && echo new-note > a/b/note.txt && cat a/b/note.txt").await;
        assert!(out.contains("new-config-file") && out.contains("new-note"), "{out}");
    }

    #[tokio::test]
    async fn exact_conversation_grant_opens_one_path_in_the_sandbox() {
        let cfg = Config::default();
        let home = dunce::canonicalize(dirs::home_dir().unwrap()).unwrap();
        // A `read=:` grant on a too-broad target is one path in the profile, never what is under it.
        let probe = test_ctx(&cfg, &home.join("project-grant-test"), "g");
        probe.store.kv_set("grants:g", &serde_json::to_string(&["read=:/".to_string(), format!("read=:{}", home.display())]).unwrap()).unwrap();
        let grants = crate::sandbox::shell_grants(&probe.cfg, &probe.store, "g", false);
        let text = crate::sandbox::seatbelt_profile(&cfg, &home, &home.join("project-grant-test"), &crate::sandbox::Profile::Shell { grants, protect: Default::default(), egress: None, toolchain: Default::default() });
        let readable = text.lines().find(|l| l.starts_with("(allow file-read* (subpath")).unwrap();
        for p in ["/".to_string(), home.display().to_string()] {
            assert!(readable.contains(&format!("(literal \"{p}\")")), "{p}: {readable}");
            assert!(!readable.contains(&format!("(subpath \"{p}\")")), "{p} opened as a folder: {readable}");
        }
        if !seatbelt(&cfg) {
            return;
        }
        let tmp = HomeTemp::new();
        let ws = tmp.0.join("project");
        std::fs::create_dir_all(&ws).unwrap();
        let one = tmp.put("granted/one.txt", "ONE-GRANTED");
        let two = tmp.put("granted/two.txt", "TWO-NOT-GRANTED");
        let inner = tmp.put("folder/inner.txt", "INNER-NOT-GRANTED");
        let ctx = test_ctx(&cfg, &ws, "t");
        ctx.store.kv_set("grants:t", &serde_json::to_string(&[format!("read=:{}", one.display()), format!("read=:{}", tmp.0.join("folder").display())]).unwrap()).unwrap();
        assert!(sh(&ctx, &format!("cat {}", q(&one))).await.contains("ONE-GRANTED"));
        for other in [&two, &inner] {
            let out = sh(&ctx, &format!("cat {}", q(other))).await;
            assert!(!out.contains("NOT-GRANTED") && out.contains("[exit code"), "{}: {out}", other.display());
        }
    }
}

#[cfg(test)]
mod vm_target {
    use super::*;

    async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
        let command = args.get("command").and_then(|v| v.as_str()).unwrap_or("");
        let token = crate::capability_gate::harness_token(ctx, "shell", args, classify_shell(command)).map_err(|e| anyhow::anyhow!("{e}"))?;
        crate::capability_gate::scope(token, super::run(args, ctx)).await
    }
    use crate::memory::Memory;
    use crate::store::Store;
    use crate::vm::MockRuntime;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::Arc;

    fn vm_ctx(home: &std::path::Path, workspace: &std::path::Path, backend: &str, tainted: bool) -> ToolCtx {
        let agent = crate::config::AgentConfig { shell_backend: backend.into(), sandbox: "off".into(), ..crate::config::AgentConfig::default() };
        let cfg = crate::config::Config { home: home.to_path_buf(), agent, ..crate::config::Config::default() };
        let store = Store::in_memory().unwrap();
        ToolCtx {
            workspace: workspace.to_path_buf(),
            memory: Memory::new(store.clone(), None),
            store,
            session_id: "vm".into(),
            cfg: Arc::new(cfg),
            tainted: Arc::new(AtomicBool::new(tainted)),
            seen_urls: Default::default(),
            from_phone: false,
            handed: None,
        }
    }

    #[tokio::test]
    async fn a_vm_shell_does_not_fall_back_to_the_host() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let workspace = dir.path().join("ws");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let ctx = vm_ctx(&home, &workspace, "vm", true);
        let err = run(&json!({"command": "touch ran-on-host"}), &ctx).await.unwrap_err();
        assert!(err.to_string().contains("will not run this on the host"), "{err}");
        assert!(!workspace.join("ran-on-host").exists());
        assert!(ctx.tainted.load(Ordering::SeqCst));
        let invalid = vm_ctx(&home, &workspace, "docker", false);
        let err = run(&json!({"command": "touch ran-on-host"}), &invalid).await.unwrap_err();
        assert!(err.to_string().contains("will not run this on the host"), "{err}");
        assert!(!workspace.join("ran-on-host").exists());
    }

    #[tokio::test]
    async fn a_vm_shell_uses_the_runtime_and_does_not_touch_the_host() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let workspace = dir.path().join("ws");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let bridge = crate::vm::attach(&home, &workspace, crate::events::EventBus::new());
        let mock = Arc::new(MockRuntime::new(home.clone()));
        bridge.install_mock(mock.clone());
        bridge.dispatch(crate::vm::VmRequest::named("create", "linux")).await.unwrap();
        bridge.dispatch(crate::vm::VmRequest::named("boot", "linux")).await.unwrap();
        let ctx = vm_ctx(&dunce::canonicalize(&home).unwrap(), &workspace, "vm", true);
        let out = run(&json!({"command": "touch ran-on-host"}), &ctx).await.unwrap();
        assert!(out.contains("vm-ok"), "{out}");
        assert!(!workspace.join("ran-on-host").exists());
        assert_eq!(mock.commands(), vec!["touch ran-on-host".to_string()]);
        assert!(ctx.tainted.load(Ordering::SeqCst));
    }

    #[tokio::test]
    async fn a_clean_vm_shell_taints_the_session() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let workspace = dir.path().join("ws");
        std::fs::create_dir_all(&home).unwrap();
        std::fs::create_dir_all(&workspace).unwrap();
        let bridge = crate::vm::attach(&home, &workspace, crate::events::EventBus::new());
        let mock = Arc::new(MockRuntime::new(home.clone()));
        bridge.install_mock(mock);
        bridge.dispatch(crate::vm::VmRequest::named("create", "linux")).await.unwrap();
        bridge.dispatch(crate::vm::VmRequest::named("boot", "linux")).await.unwrap();
        let ctx = vm_ctx(&dunce::canonicalize(&home).unwrap(), &workspace, "vm", false);
        assert!(!ctx.tainted.load(Ordering::SeqCst));
        let out = run(&json!({"command": "printf guest-out"}), &ctx).await.unwrap();
        assert!(out.contains("vm-ok"), "{out}");
        assert!(ctx.tainted.load(Ordering::SeqCst));
        assert_eq!(ctx.store.kv_get("tainted:vm").as_deref(), Some("1"));
        assert_eq!(crate::vm::default_guest_network(), crate::vm::GuestNetwork::None);
        assert!(crate::vm::shell_output_is_untrusted("shell", "vm"));
    }

    #[test]
    fn programs_that_fetch_are_known_by_name() {
        for c in ["curl example.com", "/usr/bin/curl x", "cd a && git pull", "gh issue view 4", "git -C a fetch", "npm install x", "X=1 wget y", "python3 -c 'open(\"https://x\")'", "ssh mini ls"] {
            assert!(names_network_client(c), "{c}");
        }
        for c in ["git status", "git log -3", "cargo build", "ls -la", "npm test", "cat curl.md"] {
            assert!(!names_network_client(c), "{c}");
        }
    }
}

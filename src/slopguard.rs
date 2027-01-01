//! Slopguard: a native guard against slopsquatting.
//!
//! A language model invents a package name that does not exist, an attacker registers that name
//! with malicious code, and a user or an autonomous agent installs it. No bug in the victim's code
//! is exploited; the model only has to be wrong once.
//!
//! The guard lives in the command path, not in the model prompt. Before a shell command runs, its
//! install commands are parsed and each package name is looked up in its public registry. A name
//! that does not exist blocks the command, whatever the owner approved: the approval covered the
//! command they saw, not a package a model invented. An install always asks (see
//! `tools::shell::risk`), and a risky package is named in the result. Every verdict is audited.
//!
//! It catches a model's mistakes. It is not a sandbox: a command that hides an install (a script
//! file, a variable) is not seen, and the shell sandbox and permissions still apply to it.
//!
//! A verdict always comes from a live registry response or the bundled list of popular names. A
//! registry that cannot be reached fails closed. A name that may be private (another registry on the
//! command line or in the package manager's settings) is not looked up, so it is neither blocked nor
//! sent to a public registry.

use anyhow::{Context, Result};
use serde_json::Value;
use std::path::{Path, PathBuf};
use std::sync::OnceLock;
use std::time::Duration;

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Registry {
    Npm,
    PyPi,
    Crates,
}

impl Registry {
    pub fn label(&self) -> &'static str {
        match self {
            Registry::Npm => "npm",
            Registry::PyPi => "PyPI",
            Registry::Crates => "crates.io",
        }
    }
    pub fn host(&self) -> &'static str {
        match self {
            Registry::Npm => "registry.npmjs.org",
            Registry::PyPi => "pypi.org",
            Registry::Crates => "crates.io",
        }
    }
    pub fn parse(s: &str) -> Option<Registry> {
        match s.to_ascii_lowercase().as_str() {
            "npm" => Some(Registry::Npm),
            "pypi" => Some(Registry::PyPi),
            "crates" | "crates.io" | "cargo" => Some(Registry::Crates),
            _ => None,
        }
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
pub enum Verdict {
    Safe,
    Suspicious,
    Hallucinated,
}

impl Verdict {
    pub fn label(&self) -> &'static str {
        match self {
            Verdict::Safe => "SAFE",
            Verdict::Suspicious => "SUSPICIOUS",
            Verdict::Hallucinated => "HALLUCINATED",
        }
    }
}

/// One package named by an install command.
#[derive(Clone, PartialEq, Eq, Debug)]
pub struct InstallTarget {
    pub name: String,
    pub registry: Registry,
    pub version: Option<String>,
}

#[derive(Clone, Debug)]
pub struct PackageMetadata {
    pub exists: bool,
    pub first_published_days_ago: Option<i64>,
    pub downloads_last_week: Option<u64>,
    pub has_repository: bool,
    pub has_description: bool,
    pub has_license: bool,
    pub version_count: usize,
    pub versions: Vec<String>,
    pub maintainer_count: usize,
}

impl PackageMetadata {
    fn missing() -> Self {
        PackageMetadata {
            exists: false,
            first_published_days_ago: None,
            downloads_last_week: None,
            has_repository: false,
            has_description: false,
            has_license: false,
            version_count: 0,
            versions: Vec::new(),
            maintainer_count: 0,
        }
    }
}

#[derive(Clone, Debug)]
pub struct CheckResult {
    pub name: String,
    pub registry: Registry,
    pub verdict: Verdict,
    pub score: u32,
    pub reasons: Vec<String>,
}

impl CheckResult {
    pub fn explain(&self) -> String {
        format!(
            "{} {} on {} (risk {}/100): {}",
            self.verdict.label(),
            self.name,
            self.registry.label(),
            self.score,
            self.reasons.join("; ")
        )
    }
}

// ---------------------------------------------------------------- parsing

/// Words and separators of a command line. Quotes and backslashes are honoured; `#` comments,
/// redirections and their targets are dropped, so none of them is taken for a package name. The text of a
/// here-document is dropped too, unless its line runs a shell, which then runs that text.
/// Each inner list is one simple command.
fn simple_commands(command: &str) -> Vec<Vec<String>> {
    split_commands(command, cfg!(windows))
}

fn split_commands(command: &str, powershell: bool) -> Vec<Vec<String>> {
    let mut commands = vec![Vec::new()];
    let mut word = String::new();
    let mut in_word = false;
    let mut skip_next = false;
    // The end words of the here-documents that start after this line, and the first command of the line.
    let mut documents: Vec<(String, bool)> = Vec::new();
    let mut line_from = 0;
    let mut chars = command.chars().peekable();
    // Windows paths use backslashes, and PowerShell's escape is the backtick.
    let backslash_escapes = !powershell;
    let end_word = |word: &mut String, in_word: &mut bool, skip_next: &mut bool, commands: &mut Vec<Vec<String>>| {
        if std::mem::take(in_word) {
            let done = std::mem::take(word);
            if !std::mem::take(skip_next) {
                commands.last_mut().expect("never empty").push(done);
            }
        }
    };
    while let Some(c) = chars.next() {
        match c {
            '\'' | '"' => {
                in_word = true;
                while let Some(q) = chars.next() {
                    if q == c {
                        break;
                    }
                    if q == '\\' && c == '"' && backslash_escapes && chars.peek().is_some_and(|n| matches!(n, '"' | '\\' | '$' | '`')) {
                        word.extend(chars.next());
                    } else {
                        word.push(q);
                    }
                }
            }
            '\\' if backslash_escapes => match chars.next() {
                Some('\n') | None => {}
                Some(n) => {
                    in_word = true;
                    word.push(n);
                }
            },
            // PowerShell's way to go on with the command on the next line.
            '`' if powershell && matches!(chars.peek(), Some('\n' | '\r')) => {
                chars.next_if_eq(&'\r');
                chars.next_if_eq(&'\n');
            }
            '#' if !in_word => while chars.next_if(|n| *n != '\n').is_some() {},
            '>' | '<' => {
                // `2>` and `&>`: the descriptor belongs to the redirection, not to the command.
                if in_word && word.chars().all(|d| d.is_ascii_digit()) {
                    word.clear();
                    in_word = false;
                }
                end_word(&mut word, &mut in_word, &mut skip_next, &mut commands);
                let mut operator = String::from(c);
                while let Some(n) = chars.next_if(|n| matches!(n, '>' | '<' | '&' | '|')) {
                    operator.push(n);
                }
                skip_next = true;
                if operator == "<<" && !powershell {
                    let indented = chars.next_if_eq(&'-').is_some();
                    if let Some(end) = document_end(&mut chars) {
                        documents.push((end, indented));
                        skip_next = false;
                    }
                }
            }
            '&' if chars.peek() == Some(&'>') => end_word(&mut word, &mut in_word, &mut skip_next, &mut commands),
            ';' | '\n' | '|' | '&' | '(' | ')' | '`' => {
                end_word(&mut word, &mut in_word, &mut skip_next, &mut commands);
                skip_next = false;
                if c == '\n' {
                    let run_by_a_shell = commands[line_from..].iter().any(|words| {
                        let words: Vec<&str> = words.iter().map(String::as_str).collect();
                        words.get(program_at(&words).0).is_some_and(|program| is_shell(program))
                    });
                    for (end, indented) in documents.drain(..) {
                        if !run_by_a_shell {
                            skip_document(&mut chars, &end, indented);
                        }
                    }
                    line_from = commands.len();
                }
                commands.push(Vec::new());
            }
            c if c.is_whitespace() => end_word(&mut word, &mut in_word, &mut skip_next, &mut commands),
            c => {
                in_word = true;
                word.push(c);
            }
        }
    }
    end_word(&mut word, &mut in_word, &mut skip_next, &mut commands);
    commands.retain(|c| !c.is_empty());
    commands
}

/// The word that ends a here-document, without its quotes.
fn document_end(chars: &mut std::iter::Peekable<std::str::Chars<'_>>) -> Option<String> {
    while chars.next_if(|c| matches!(c, ' ' | '\t')).is_some() {}
    let mut end = String::new();
    while let Some(c) = chars.next_if(|c| !c.is_whitespace() && !matches!(c, ';' | '|' | '&' | '(' | ')' | '<' | '>')) {
        if !matches!(c, '\'' | '"' | '\\') {
            end.push(c);
        }
    }
    (!end.is_empty()).then_some(end)
}

/// Goes past the lines of a here-document and the line that ends it.
fn skip_document(chars: &mut std::iter::Peekable<std::str::Chars<'_>>, end: &str, indented: bool) {
    while chars.peek().is_some() {
        let line: String = chars.by_ref().take_while(|c| *c != '\n').collect();
        let line = line.trim_end_matches('\r');
        if (if indented { line.trim_start_matches('\t') } else { line }) == end {
            return;
        }
    }
}

fn is_shell(program: &str) -> bool {
    matches!(program.rsplit('/').next(), Some("sh" | "bash" | "zsh" | "dash" | "ksh" | "fish"))
}

/// How a command names what it installs.
struct Verb {
    registry: Registry,
    /// Arguments before the first package name.
    skip: usize,
    /// It runs one package; what follows the first name is that program's own arguments.
    runs_one: bool,
}

/// The package managers whose install commands the guard understands.
fn install_verb(program: &str, args: &[&str]) -> Option<Verb> {
    let sub = args.first().copied().unwrap_or("");
    let second = args.get(1).copied().unwrap_or("");
    let verb = |registry, skip, runs_one| Some(Verb { registry, skip, runs_one });
    match (program, sub) {
        ("npm", "install" | "i" | "add" | "in" | "ins" | "inst" | "insta" | "instal" | "isnt" | "isnta" | "isntal" | "isntall" | "install-test" | "it") => verb(Registry::Npm, 1, false),
        ("npm", "exec" | "x") => verb(Registry::Npm, 1, true),
        ("npx" | "bunx", _) => verb(Registry::Npm, 0, true),
        ("pnpm", "add" | "install" | "i") => verb(Registry::Npm, 1, false),
        ("pnpm" | "yarn", "dlx") | ("bun", "x") => verb(Registry::Npm, 1, true),
        ("yarn", "global") if second == "add" => verb(Registry::Npm, 2, false),
        ("yarn", "add") | ("bun", "add" | "install" | "i") => verb(Registry::Npm, 1, false),
        // `pip`, `pip3` and `pip3.12`.
        (pip, "install") if pip.strip_prefix("pip").is_some_and(|version| version.chars().all(|c| c.is_ascii_digit() || c == '.')) => verb(Registry::PyPi, 1, false),
        ("pipx", "install") => verb(Registry::PyPi, 1, false),
        ("pipx", "run") => verb(Registry::PyPi, 1, true),
        ("uvx", _) => verb(Registry::PyPi, 0, true),
        ("uv", "add") => verb(Registry::PyPi, 1, false),
        ("uv", "pip" | "tool") if second == "install" => verb(Registry::PyPi, 2, false),
        ("uv", "tool") if second == "run" => verb(Registry::PyPi, 2, true),
        ("cargo", "add" | "install") => verb(Registry::Crates, 1, false),
        _ => None,
    }
}

/// Flags that name the package itself: `npx -p typescript tsc`, `pipx run --spec black black`.
fn flag_names_package(program: &str, verb: &Verb, flag: &str) -> bool {
    match program {
        "npx" | "npm" | "pnpm" | "yarn" | "bunx" | "bun" => verb.runs_one && matches!(flag, "-p" | "--package"),
        "pipx" => flag == "--spec",
        "uvx" | "uv" => verb.runs_one && flag == "--from",
        _ => false,
    }
}

/// Flags that take the next word as their value.
fn flag_takes_value(registry: Registry, flag: &str) -> bool {
    match registry {
        Registry::Npm => matches!(flag, "--prefix" | "--tag" | "-w" | "--workspace" | "--loglevel" | "--cache" | "--userconfig" | "--filter" | "-F" | "-C" | "--dir" | "--cwd" | "-c" | "--call"),
        Registry::PyPi => matches!(
            flag,
            "-r" | "--requirement" | "-c" | "--constraint" | "-e" | "--editable" | "-t" | "--target" | "--prefix" | "--root" | "--python" | "-p" | "--python-version" | "--platform" | "--implementation" | "--abi" | "--cache-dir" | "--cert" | "--proxy" | "--timeout" | "--retries" | "--no-binary" | "--only-binary" | "--log" | "--src" | "--config-settings" | "-C" | "--report" | "--pip-args" | "--suffix" | "--extra" | "--group" | "--package" | "--optional" | "--directory" | "--project" | "--with"
        ),
        Registry::Crates => matches!(
            flag,
            "-F" | "--features" | "--version" | "--vers" | "--bin" | "--example" | "--target" | "--target-dir" | "--profile" | "-j" | "--jobs" | "--root" | "--config" | "-Z" | "--rename" | "-p" | "--package" | "--manifest-path" | "--color" | "--message-format"
        ),
    }
}

/// Flags that take the packages from somewhere other than the public registry.
fn flag_changes_source(registry: Registry, flag: &str) -> bool {
    match registry {
        Registry::Npm => flag == "--registry",
        Registry::PyPi => matches!(flag, "-i" | "--index-url" | "--extra-index-url" | "--index" | "--default-index" | "-f" | "--find-links" | "--no-index"),
        Registry::Crates => matches!(flag, "--registry" | "--index" | "--git" | "--path"),
    }
}

/// Whether `name` could be a package in `registry`. Paths, addresses, `user/repo` shorthands and shell
/// variables are not, and are left to the ordinary permission flow.
fn is_registry_name(name: &str, registry: Registry) -> bool {
    let plain = |s: &str, extra: &str| s.starts_with(|c: char| c.is_ascii_alphanumeric()) && s.chars().all(|c| c.is_ascii_alphanumeric() || extra.contains(c));
    let archive = [".tgz", ".whl", ".tar.gz", ".zip"].iter().any(|end| name.ends_with(end));
    !archive
        && match registry {
            Registry::Npm => match name.strip_prefix('@') {
                Some(scoped) => scoped.split_once('/').is_some_and(|(scope, rest)| plain(scope, "-_.~") && plain(rest, "-_.~")),
                None => plain(name, "-_.~"),
            },
            Registry::PyPi => plain(name, "-_."),
            Registry::Crates => plain(name, "-_"),
        }
}

/// Split `name@version`, `@scope/name@version`, `alias@npm:name@version`, and `name[extra]==version`
/// into the registry name and the exact version, when one is pinned.
fn split_version(token: &str, registry: Registry) -> (String, Option<String>) {
    if registry == Registry::PyPi {
        // The name ends where its extras, version bounds, marker or `@ address` begin.
        let end = token.find(|c: char| "[=<>~!;@ ".contains(c)).unwrap_or(token.len());
        let pinned = token.split_once("==").map(|(_, v)| v.trim_start_matches('=').split([';', ',', ' ']).next().unwrap_or("").to_string());
        return (token[..end].to_string(), pinned.filter(|v| !v.is_empty() && !v.contains('*')));
    }
    let token = token.split_once("@npm:").map_or(token, |(_, real)| real);
    match token.rfind('@').filter(|at| *at > 0) {
        Some(at) => {
            let version = &token[at + 1..];
            let exact = version.split('.').count() >= 3 && version.starts_with(|c: char| c.is_ascii_digit()) && !version.contains(['x', '*', ' ', '|']);
            (token[..at].to_string(), exact.then(|| version.to_string()))
        }
        None => (token.to_string(), None),
    }
}

/// Where a command's package names may resolve without the public registry.
pub struct Local<'a> {
    /// The folder the command starts in.
    pub workspace: &'a Path,
    /// The user's home folder, for the package managers' own settings.
    pub home: &'a Path,
}

impl Local<'_> {
    /// A tool that `npx` and its like find in the project, and so never download.
    fn has_tool(&self, dir: &Path, name: &str) -> bool {
        dir.ancestors().take_while(|d| d.starts_with(self.workspace)).any(|d| {
            let bin = d.join("node_modules/.bin");
            bin.join(name).exists() || bin.join(format!("{name}.cmd")).exists()
        })
    }

    /// Whether the package manager's settings send `name` to another registry.
    fn is_private(&self, dir: &Path, name: &str, registry: Registry) -> bool {
        let lines = |files: Vec<PathBuf>| files.into_iter().filter_map(|f| std::fs::read_to_string(f).ok()).flat_map(|t| t.lines().map(|l| l.trim().replace(' ', "")).collect::<Vec<_>>()).collect::<Vec<_>>();
        let env = |vars: &[&str]| vars.iter().any(|v| std::env::var_os(v).is_some_and(|v| !v.is_empty()));
        match registry {
            Registry::Npm => {
                let scope = name.split_once('/').map(|(scope, _)| format!("{scope}:registry="));
                let public = |url: &str| url.contains("//registry.npmjs.org") || url.contains("//registry.yarnpkg.com");
                env(&["npm_config_registry", "NPM_CONFIG_REGISTRY"])
                    || lines(vec![dir.join(".npmrc"), self.workspace.join(".npmrc"), self.home.join(".npmrc")])
                        .iter()
                        .any(|l| l.strip_prefix("registry=").or_else(|| l.strip_prefix(scope.as_deref()?)).is_some_and(|url| !public(url)))
            }
            Registry::PyPi => {
                env(&["PIP_INDEX_URL", "PIP_EXTRA_INDEX_URL", "UV_INDEX", "UV_INDEX_URL", "UV_DEFAULT_INDEX", "UV_EXTRA_INDEX_URL"])
                    || lines(vec![self.home.join(".pip/pip.conf"), self.home.join(".config/pip/pip.conf"), self.home.join("Library/Application Support/pip/pip.conf"), self.home.join("pip/pip.ini"), self.home.join("AppData/Roaming/pip/pip.ini")])
                        .iter()
                        .any(|l| ["index-url=", "extra-index-url=", "find-links="].iter().any(|k| l.starts_with(k)))
                    || lines(vec![dir.join("pyproject.toml"), dir.join("uv.toml"), self.workspace.join("pyproject.toml")]).iter().any(|l| l == "[[tool.uv.index]]" || l == "[[index]]")
            }
            Registry::Crates => false,
        }
    }
}

/// Every package an install command in `command` would fetch from a public registry. Handles chained
/// commands (`cd x && npm i foo`), leading assignments, `sudo` and `env`, and `python -m pip`.
/// It also reads the command that a shell or `eval` is given as text.
pub fn install_targets(command: &str, local: &Local) -> Vec<InstallTarget> {
    let mut targets: Vec<InstallTarget> = Vec::new();
    add_targets(command, local.workspace.to_path_buf(), local, 0, &mut targets);
    targets
}

fn add_targets(command: &str, mut dir: PathBuf, local: &Local, depth: usize, targets: &mut Vec<InstallTarget>) {
    for words in simple_commands(command) {
        let words: Vec<&str> = words.iter().map(String::as_str).collect();
        if let ["cd", to] = words[..] {
            dir.push(to);
            continue;
        }
        if let Some(inner) = command_in_text(&words).filter(|_| depth < 5) {
            add_targets(&inner, dir.clone(), local, depth + 1, targets);
            continue;
        }
        for target in command_targets(&words, &dir, local) {
            if !targets.contains(&target) {
                targets.push(target);
            }
        }
    }
}

/// The command in `bash -c '...'` or `eval ...`.
fn command_in_text(words: &[&str]) -> Option<String> {
    let at = program_at(words).0;
    let args = words.get(at + 1..)?;
    match words[at].rsplit('/').next()? {
        "eval" => Some(args.join(" ")),
        program if is_shell(program) => {
            // `-c` may stand with other options, as in `-lc`. The command is the first word after them all.
            let runs_text = args.iter().take_while(|a| a.starts_with(['-', '+'])).any(|a| !a.starts_with("--") && a.contains('c'));
            args.iter().find(|a| !a.starts_with(['-', '+'])).filter(|_| runs_text).map(|a| a.to_string())
        }
        _ => None,
    }
}

/// Where the program's name is, past assignments and commands that run another one (`sudo -u ada npm`), and
/// whether an assignment names another registry.
fn program_at(words: &[&str]) -> (usize, bool) {
    let mut own_source = false;
    let mut runner = "";
    let mut at = 0;
    while let Some(word) = words.get(at) {
        if is_assignment(word) {
            let key = word.to_ascii_lowercase();
            own_source |= ["registry=", "index_url=", "uv_index=", "uv_default_index=", "find_links="].iter().any(|k| key.contains(k));
        } else if !runner.is_empty() && word.starts_with('-') {
            let with_value: &[&str] = match runner {
                "sudo" => &["-u", "--user", "-g", "--group", "-h", "--host", "-p", "--prompt", "-C", "-T", "-U", "-D", "--chdir", "-R", "-r", "-t"],
                "env" => &["-u", "--unset", "-C", "--chdir"],
                "nice" => &["-n"],
                "timeout" => &["-s", "--signal", "-k", "--kill-after"],
                "time" => &["-f", "-o"],
                "exec" => &["-a"],
                _ => &[],
            };
            at += with_value.contains(word) as usize;
        } else if runner == "timeout" && word.starts_with(|c: char| c.is_ascii_digit()) {
            // How long it may take.
        } else if matches!(*word, "sudo" | "env" | "time" | "nohup" | "exec" | "command" | "nice" | "timeout") {
            runner = word;
        } else {
            break;
        }
        at += 1;
    }
    (at, own_source)
}

fn is_assignment(word: &str) -> bool {
    word.split_once('=').is_some_and(|(key, _)| !key.is_empty() && !key.starts_with(|c: char| c.is_ascii_digit()) && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_'))
}

fn command_targets(words: &[&str], dir: &Path, local: &Local) -> Vec<InstallTarget> {
    let (mut at, mut own_source) = program_at(words);
    let Some(mut program) = words.get(at) else { return Vec::new() };
    if matches!(*program, "py") || program.rsplit('/').next().is_some_and(|p| p.starts_with("python")) {
        if words.get(at + 1) != Some(&"-m") {
            return Vec::new();
        }
        at += 2;
        let Some(module) = words.get(at) else { return Vec::new() };
        program = module;
    }
    let program = program.rsplit(['/', '\\']).next().unwrap_or(program).trim_end_matches(".exe").trim_end_matches(".cmd");
    let mut args = &words[at + 1..];
    // Options may stand before the subcommand: `npm -g install x`, `cargo +nightly add x`.
    let registry = match program {
        "npm" | "pnpm" | "yarn" | "bun" => Some(Registry::Npm),
        "cargo" => Some(Registry::Crates),
        "uv" => Some(Registry::PyPi),
        pip if pip.starts_with("pip") => Some(Registry::PyPi),
        _ => None,
    };
    while let Some((registry, option)) = registry.zip(args.first().filter(|a| a.starts_with(['-', '+']))) {
        let (flag, value) = option.split_once('=').map_or((*option, None), |(f, v)| (f, Some(v)));
        own_source |= flag_changes_source(registry, flag);
        let takes_next = value.is_none() && (flag_takes_value(registry, flag) || flag_changes_source(registry, flag) && flag != "--no-index");
        args = args.get(1 + takes_next as usize..).unwrap_or_default();
    }
    let Some(verb) = install_verb(program, args) else { return Vec::new() };
    let registry = verb.registry;
    let mut names: Vec<&str> = Vec::new();
    let mut named_by_flag = false;
    let mut rest = args[verb.skip..].iter().copied();
    while let Some(word) = rest.next() {
        if word == "--" {
            continue;
        }
        if !word.starts_with('-') {
            if !(verb.runs_one && named_by_flag) {
                names.push(word);
            }
            if verb.runs_one {
                break;
            }
            continue;
        }
        let (flag, value) = word.split_once('=').map_or((word, None), |(f, v)| (f, Some(v)));
        if flag_changes_source(registry, flag) {
            own_source = true;
        } else if flag_names_package(program, &verb, flag) {
            names.extend(value.or_else(|| rest.next()));
            named_by_flag = true;
        } else if value.is_none() && flag_takes_value(registry, flag) {
            rest.next();
        }
    }
    if own_source {
        return Vec::new();
    }
    names
        .into_iter()
        .map(|word| (word, split_version(word, registry)))
        .filter(|(_, (name, _))| is_registry_name(name, registry))
        .filter(|(word, (name, _))| !(verb.runs_one && !named_by_flag && registry == Registry::Npm && local.has_tool(dir, word)) && !local.is_private(dir, name, registry))
        .map(|(_, (name, version))| InstallTarget { name, registry, version })
        .collect()
}

// ---------------------------------------------------------------- scoring

fn top_names(registry: Registry) -> &'static [String] {
    static NPM: OnceLock<Vec<String>> = OnceLock::new();
    static PYPI: OnceLock<Vec<String>> = OnceLock::new();
    static CRATES: OnceLock<Vec<String>> = OnceLock::new();
    let load = |raw: &str| -> Vec<String> {
        serde_json::from_str::<Value>(raw)
            .ok()
            .and_then(|v| {
                v.get("names")?.as_array().map(|a| {
                    a.iter().filter_map(|n| n.as_str().map(str::to_string)).collect()
                })
            })
            .unwrap_or_default()
    };
    match registry {
        Registry::Npm => NPM.get_or_init(|| load(include_str!("data/top-npm.json"))),
        Registry::PyPi => PYPI.get_or_init(|| load(include_str!("data/top-pypi.json"))),
        // A short hand list of the crates an invented name is likeliest to
        // shadow; crates.io has no top-200 snapshot in the original engine.
        Registry::Crates => CRATES.get_or_init(|| {
            [
                "serde", "tokio", "anyhow", "clap", "regex", "rand", "log", "itertools",
                "thiserror", "reqwest", "axum", "chrono", "uuid", "base64", "futures",
                "tracing", "hyper", "syn", "quote", "proc-macro2", "libc", "bitflags",
                "once_cell", "lazy_static", "serde_json", "toml", "url", "sha2", "hmac",
                "sqlx", "diesel", "rusqlite", "image", "notify", "walkdir", "tempfile",
                "criterion", "proptest", "async-trait", "pin-project", "bytes", "mio",
            ]
            .iter()
            .map(|s| s.to_string())
            .collect()
        }),
    }
}

pub fn levenshtein(a: &str, b: &str) -> usize {
    let a: Vec<char> = a.chars().collect();
    let b: Vec<char> = b.chars().collect();
    let mut prev: Vec<usize> = (0..=b.len()).collect();
    let mut cur = vec![0; b.len() + 1];
    for i in 1..=a.len() {
        cur[0] = i;
        for j in 1..=b.len() {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            cur[j] = (prev[j] + 1).min(cur[j - 1] + 1).min(prev[j - 1] + cost);
        }
        std::mem::swap(&mut prev, &mut cur);
    }
    prev[b.len()]
}

fn normalize(name: &str) -> String {
    name.to_ascii_lowercase().replace(['-', '_', '.'], "")
}

fn is_transposition(a: &str, b: &str) -> bool {
    let a: Vec<char> = a.chars().collect();
    let b: Vec<char> = b.chars().collect();
    if a.len() != b.len() {
        return false;
    }
    let diff: Vec<usize> = (0..a.len()).filter(|&i| a[i] != b[i]).collect();
    diff.len() == 2
        && diff[1] == diff[0] + 1
        && a[diff[0]] == b[diff[1]]
        && a[diff[1]] == b[diff[0]]
}

#[derive(Debug, Clone)]
pub struct TyposquatMatch {
    pub target: String,
    pub distance: usize,
    pub kind: &'static str,
}

pub fn find_typosquat(name: &str, candidates: &[String]) -> Option<TyposquatMatch> {
    let lower = name.to_ascii_lowercase();
    // A popular name is not a misspelling of another one (`preact` of `react`, `boto` of `boto3`).
    if candidates.iter().any(|c| c.eq_ignore_ascii_case(name)) {
        return None;
    }
    let normalized = normalize(name);
    let mut best: Option<TyposquatMatch> = None;
    for candidate in candidates {
        let target = candidate.to_ascii_lowercase();
        if normalize(candidate) == normalized {
            return Some(TyposquatMatch { target: candidate.clone(), distance: 0, kind: "separator" });
        }
        let found = if lower == format!("{target}s") || target == format!("{lower}s") {
            Some((1, "plural"))
        } else if is_transposition(&lower, &target) {
            Some((1, "transposition"))
        } else {
            match levenshtein(&lower, &target) {
                1 => Some((1, "edit-distance-1")),
                // Two letters are half of a short name: `tox` is no misspelling of `six`.
                2 if lower.chars().count() >= 5 => Some((2, "edit-distance-2")),
                _ => None,
            }
        };
        if let Some((distance, kind)) = found {
            if best.as_ref().is_none_or(|b| distance < b.distance) {
                best = Some(TyposquatMatch { target: candidate.clone(), distance, kind });
            }
        }
    }
    best
}

const SUSPICIOUS_SCORE: u32 = 50;

/// Weekly downloads at which a package is established, whatever its name resembles.
const ESTABLISHED_DOWNLOADS: u64 = 100_000;

/// The age and number of releases that say the same where the registry has no download count.
const ESTABLISHED_DAYS: i64 = 3 * 365;
const ESTABLISHED_VERSIONS: usize = 10;

/// Score live registry metadata, with the signals and weights of the standalone slopguard engine
/// (github.com/fernandogarzaaa/slopguard).
pub fn score_package(
    name: &str,
    registry: Registry,
    metadata: &PackageMetadata,
    requested_version: Option<&str>,
) -> (Verdict, u32, Vec<String>) {
    let mut reasons = Vec::new();
    let mut score: u32 = 0;

    if !metadata.exists {
        reasons.push(format!("not found in the {} registry", registry.label()));
        if let Some(m) = find_typosquat(name, top_names(registry)) {
            reasons.push(format!(
                "closely resembles {} ({}, edit distance {})",
                m.target, m.kind, m.distance
            ));
        }
        return (Verdict::Hallucinated, 100, reasons);
    }

    if let Some(downloads) = metadata.downloads_last_week.filter(|d| *d >= ESTABLISHED_DOWNLOADS) {
        return (Verdict::Safe, 0, vec![format!("{downloads} downloads in the last week")]);
    }

    if let Some(age) = metadata.first_published_days_ago {
        let points = if age < 7 {
            35
        } else if age < 30 {
            25
        } else if age < 90 {
            12
        } else if age < 365 {
            5
        } else {
            0
        };
        if points > 0 {
            score += points;
            reasons.push(format!("first published {age} days ago"));
        }
    }
    if let Some(downloads) = metadata.downloads_last_week {
        let points = if downloads < 100 {
            20
        } else if downloads < 1_000 {
            12
        } else if downloads < 10_000 {
            5
        } else {
            0
        };
        if points > 0 {
            score += points;
            reasons.push(format!("only {downloads} downloads in the last week"));
        }
    }
    if !metadata.has_repository {
        score += 15;
        reasons.push("no repository URL listed".into());
    }
    if !metadata.has_description {
        score += 5;
        reasons.push("no description".into());
    }
    if !metadata.has_license {
        score += 5;
        reasons.push("no license declared".into());
    }
    if metadata.version_count == 1 {
        score += 10;
        reasons.push("only one version published".into());
    } else if metadata.version_count <= 3 {
        score += 5;
        reasons.push(format!("only {} versions published", metadata.version_count));
    }
    if metadata.maintainer_count == 1 {
        score += 3;
        reasons.push("single maintainer".into());
    }
    if let Some(version) = requested_version {
        if !metadata.versions.iter().any(|v| v == version) {
            score += 30;
            reasons.push(format!("version {version} is not published"));
        }
    }
    // PyPI gives no download count. A package that has been there for years with many releases is known too.
    let long_known = metadata.downloads_last_week.is_none() && metadata.first_published_days_ago.is_some_and(|age| age >= ESTABLISHED_DAYS) && metadata.version_count >= ESTABLISHED_VERSIONS;
    if let Some(m) = find_typosquat(name, top_names(registry)).filter(|_| !long_known) {
        if m.distance <= 1 {
            score += 50;
            reasons.push(format!(
                "closely resembles {} ({}, edit distance {})",
                m.target, m.kind, m.distance
            ));
        } else {
            score += 25;
            reasons.push(format!(
                "resembles {} ({}, edit distance {})",
                m.target, m.kind, m.distance
            ));
        }
    }

    let score = score.min(100);
    let verdict = if score >= SUSPICIOUS_SCORE { Verdict::Suspicious } else { Verdict::Safe };
    if verdict == Verdict::Safe {
        reasons.push("no risk signals found".into());
    }
    (verdict, score, reasons)
}

// ---------------------------------------------------------------- registry

fn days_ago(rfc3339: &str) -> Option<i64> {
    let then = chrono::DateTime::parse_from_rfc3339(rfc3339).ok()?;
    Some((chrono::Utc::now() - then.with_timezone(&chrono::Utc)).num_days())
}

async fn fetch_json(client: &reqwest::Client, url: &str) -> Result<Option<Value>> {
    let response = client
        .get(url)
        .header("Accept", "application/json")
        .header("User-Agent", "heron (https://github.com/fernandogarzaaa/HERON-Project)")
        .timeout(Duration::from_secs(15))
        .send()
        .await
        .with_context(|| format!("could not reach the registry at {url}"))?;
    if response.status() == reqwest::StatusCode::NOT_FOUND {
        return Ok(None);
    }
    let status = response.status();
    if !status.is_success() {
        anyhow::bail!("registry request failed with HTTP {status} for {url}");
    }
    Ok(Some(response.json().await.context("registry returned unreadable JSON")?))
}

fn url_escape(name: &str) -> String {
    name.replace('@', "%40").replace('/', "%2F")
}

async fn fetch_metadata(
    client: &reqwest::Client,
    at: &Registries,
    name: &str,
    registry: Registry,
) -> Result<PackageMetadata> {
    match registry {
        Registry::Npm => {
            // Downloads first: they settle a popular package without its full document, which can
            // run to many megabytes. They are a signal only, so a failure here is not an error.
            let downloads = fetch_json(client, &format!("{}/downloads/point/last-week/{}", at.npm_downloads, name)).await.ok().flatten();
            let downloads = downloads.and_then(|d| d.get("downloads").and_then(Value::as_u64));
            if downloads.is_some_and(|d| d >= ESTABLISHED_DOWNLOADS) {
                return Ok(PackageMetadata { exists: true, downloads_last_week: downloads, ..PackageMetadata::missing() });
            }
            let Some(body) = fetch_json(client, &format!("{}/{}", at.npm, url_escape(name))).await? else {
                return Ok(PackageMetadata::missing());
            };
            let versions: Vec<String> = body
                .get("versions")
                .and_then(Value::as_object)
                .map(|v| v.keys().cloned().collect())
                .unwrap_or_default();
            let repository = match body.get("repository") {
                Some(Value::String(s)) => !s.is_empty(),
                Some(v) => v.get("url").and_then(Value::as_str).is_some_and(|s| !s.is_empty()),
                None => false,
            };
            Ok(PackageMetadata {
                exists: true,
                first_published_days_ago: body
                    .get("time")
                    .and_then(|t| t.get("created"))
                    .and_then(Value::as_str)
                    .and_then(days_ago),
                downloads_last_week: downloads,
                has_repository: repository,
                has_description: body
                    .get("description")
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                has_license: body
                    .get("license")
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                version_count: versions.len(),
                versions,
                maintainer_count: body
                    .get("maintainers")
                    .and_then(Value::as_array)
                    .map_or(0, |a| a.len()),
            })
        }
        Registry::PyPi => {
            let Some(body) = fetch_json(client, &format!("{}/pypi/{}/json", at.pypi, url_escape(name))).await? else {
                return Ok(PackageMetadata::missing());
            };
            let info = body.get("info").cloned().unwrap_or(Value::Null);
            let releases = body.get("releases").and_then(Value::as_object);
            let versions: Vec<String> =
                releases.map(|r| r.keys().cloned().collect()).unwrap_or_default();
            let first = releases.and_then(|r| {
                r.values()
                    .filter_map(Value::as_array)
                    .flatten()
                    .filter_map(|f| f.get("upload_time_iso_8601").and_then(Value::as_str))
                    .min()
                    .map(str::to_string)
            });
            let has_repository = info
                .get("project_urls")
                .and_then(Value::as_object)
                .is_some_and(|urls| {
                    urls.iter().any(|(k, v)| {
                        let k = k.to_ascii_lowercase();
                        k.contains("source")
                            || k.contains("repository")
                            || k.contains("code")
                            || v.as_str().is_some_and(|s| {
                                s.contains("github.com") || s.contains("gitlab.com")
                            })
                    })
                });
            Ok(PackageMetadata {
                exists: true,
                first_published_days_ago: first.as_deref().and_then(days_ago),
                downloads_last_week: None,
                has_repository,
                has_description: info
                    .get("summary")
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                has_license: ["license", "license_expression"].iter().any(|k| info.get(*k).and_then(Value::as_str).is_some_and(|s| !s.is_empty())),
                version_count: versions.len(),
                versions,
                maintainer_count: usize::from(
                    info.get("maintainer").and_then(Value::as_str).is_some_and(|s| !s.is_empty())
                        || info.get("author").and_then(Value::as_str).is_some_and(|s| !s.is_empty()),
                ),
            })
        }
        Registry::Crates => {
            let Some(body) = fetch_json(client, &format!("{}/api/v1/crates/{}", at.crates, url_escape(name))).await? else {
                return Ok(PackageMetadata::missing());
            };
            let krate = body.get("crate").cloned().unwrap_or(Value::Null);
            let versions: Vec<String> = body
                .get("versions")
                .and_then(Value::as_array)
                .map(|a| {
                    a.iter()
                        .filter_map(|v| v.get("num").and_then(Value::as_str).map(str::to_string))
                        .collect()
                })
                .unwrap_or_default();
            Ok(PackageMetadata {
                exists: true,
                first_published_days_ago: krate
                    .get("created_at")
                    .and_then(Value::as_str)
                    .and_then(days_ago),
                // crates.io counts the last 90 days.
                downloads_last_week: krate.get("recent_downloads").and_then(Value::as_u64).map(|d| d / 13),
                has_repository: krate
                    .get("repository")
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                has_description: krate
                    .get("description")
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                has_license: body
                    .get("versions")
                    .and_then(Value::as_array)
                    .and_then(|a| a.first())
                    .and_then(|v| v.get("license"))
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                version_count: versions.len(),
                versions,
                // crates.io owners need a second call; unknown counts as no signal.
                maintainer_count: 0,
            })
        }
    }
}

/// Where the registries answer.
pub struct Registries {
    npm: String,
    npm_downloads: String,
    pypi: String,
    crates: String,
}

impl Registries {
    /// The public registries.
    pub fn public() -> Registries {
        #[cfg(test)]
        if let Ok(base) = TEST_BASE.try_with(Clone::clone) {
            return Registries { npm: base.clone(), npm_downloads: base.clone(), pypi: base.clone(), crates: base };
        }
        Registries { npm: "https://registry.npmjs.org".into(), npm_downloads: "https://api.npmjs.org".into(), pypi: "https://pypi.org".into(), crates: "https://crates.io".into() }
    }
}

#[cfg(test)]
tokio::task_local! {
    /// A stand-in for every registry, for tests that go through the shell tool.
    pub(crate) static TEST_BASE: String;
}

/// Check one package. A name on the bundled list of popular packages needs no request.
pub async fn check_package(client: &reqwest::Client, at: &Registries, target: &InstallTarget) -> Result<CheckResult> {
    let result = |verdict, score, reasons| CheckResult { name: target.name.clone(), registry: target.registry, verdict, score, reasons };
    if top_names(target.registry).iter().any(|n| n.eq_ignore_ascii_case(&target.name)) {
        return Ok(result(Verdict::Safe, 0, vec!["a well-known package".into()]));
    }
    let metadata = fetch_metadata(client, at, &target.name, target.registry)
        .await
        .with_context(|| format!("{} could not be checked on {}, so nothing was installed", target.name, target.registry.label()))?;
    let (verdict, score, reasons) = score_package(&target.name, target.registry, &metadata, target.version.as_deref());
    Ok(result(verdict, score, reasons))
}

/// Check every package, side by side, in order. Fails closed: a registry that cannot be reached is an
/// error, never a silent SAFE.
pub async fn check_all(targets: &[InstallTarget]) -> Result<Vec<CheckResult>> {
    if targets.is_empty() {
        return Ok(Vec::new());
    }
    let (client, at) = (reqwest::Client::new(), Registries::public());
    let mut checks = Vec::with_capacity(targets.len());
    for target in targets {
        checks.push(check_package(&client, &at, target));
    }
    futures_util::future::try_join_all(checks).await
}

#[cfg(test)]
mod tests {
    use super::*;

    fn in_folder(command: &str, workspace: &Path) -> Vec<String> {
        install_targets(command, &Local { workspace, home: &workspace.join("home") }).into_iter().map(|t| t.name).collect()
    }

    fn names(command: &str) -> Vec<String> {
        in_folder(command, Path::new("/nowhere/ws"))
    }

    #[test]
    fn every_install_form_names_its_packages() {
        for (command, want) in [
            ("npm install express", &["express"][..]),
            ("npm i -D typescript @types/node", &["typescript", "@types/node"]),
            ("npx create-react-app my-app", &["create-react-app"]),
            ("npx -p typescript tsc --init", &["typescript"]),
            ("npm exec --package=cowsay -- cowsay hi", &["cowsay"]),
            ("pnpm add lodash", &["lodash"]),
            ("yarn add react react-dom", &["react", "react-dom"]),
            ("yarn dlx degit a/b", &["degit"]),
            ("bun add zod", &["zod"]),
            ("npm i mine@npm:left-pad@1.3.0", &["left-pad"]),
            ("pip install requests", &["requests"]),
            ("python3 -m pip install flask==3.0.0", &["flask"]),
            ("/usr/bin/python3.12 -m pip install flask", &["flask"]),
            ("pip install 'httpx[http2]>=0.27; python_version > \"3.8\"' rich", &["httpx", "rich"]),
            ("pipx run --spec black black .", &["black"]),
            ("uvx --from httpie http GET x", &["httpie"]),
            ("uv add httpx", &["httpx"]),
            ("uv pip install rich", &["rich"]),
            ("cargo add serde tokio -F full", &["serde", "tokio"]),
            ("cargo install ripgrep --locked --version 14.1.0", &["ripgrep"]),
            ("cd app && npm install express && npm test", &["express"]),
            ("CI=1 sudo -n npm i x; env A=b npm i y", &["x", "y"]),
            ("echo $(npm i inner) `npm i ticks`", &["inner", "ticks"]),
        ] {
            assert_eq!(names(command), want, "{command}");
        }
    }

    #[test]
    fn a_command_goes_on_over_a_line_break_as_its_shell_says() {
        let whole = [["npm", "i", "a", "b"]];
        assert_eq!(split_commands("npm i a \\\n  b", false), whole);
        assert_eq!(split_commands("npm i a `\n  b", true), whole);
        assert_eq!(split_commands("npm i a `\r\n  b", true), whole);
        assert_eq!(split_commands(r"cd C:\app; npm i a", true), [vec!["cd", r"C:\app"], vec!["npm", "i", "a"]]);
    }

    #[test]
    fn an_install_is_seen_through_what_wraps_it() {
        for command in [
            "bash -c 'npm install ghost'",
            "zsh -lc \"cd app && npm i ghost\"",
            "sudo sh -e -c 'npm i ghost'",
            "bash -c \"sh -c 'npm i ghost'\"",
            "eval \"npm install ghost\"",
            "eval npm install ghost",
            "sudo -u ada npm i ghost",
            "env -u CI A=b npm i ghost",
            "timeout -k 5 30s npm i ghost",
            "nice -n 10 npm i ghost",
            "npm isntall ghost",
            "npm in ghost",
            "npm -g install ghost",
            "npm --prefix app install ghost",
            "yarn global add ghost",
            "pip3.12 install ghost",
            "python3.12 -m pip --no-cache-dir install ghost",
            "cargo +nightly add ghost",
        ] {
            assert_eq!(names(command), ["ghost"], "{command}");
        }
        for command in ["npm --registry https://npm.corp install ghost", "bash run.sh npm install ghost", "bash --login -c", "echo -c 'npm i ghost'", "npm -g", "sudo -u"] {
            assert!(names(command).is_empty(), "{command}");
        }
    }

    #[test]
    fn what_is_not_a_package_name_is_never_looked_up() {
        for command in [
            "npm test",
            "npm install",
            "npm ci",
            "pip install -r requirements.txt",
            "pip install -e .",
            "npm install ./local ../up /abs ~/home file:x git+https://h/r.git https://h/x.tgz user/repo github:user/repo a.tgz",
            "pip install ./dist/x.whl y.whl",
            "cargo install --path .",
            "cargo add thing --git https://h/r",
            "cargo build --release",
            "npm install $PKG",
            "echo npm install nope",
            "git commit -m 'npm install nope'",
            "python3 setup.py install nope",
            "ls # npm install nope",
        ] {
            assert_eq!(names(command), Vec::<String>::new(), "{command}");
        }
    }

    #[test]
    fn redirections_and_background_marks_are_not_packages() {
        for command in ["npm i express > log.txt 2>&1", "npm i express 2>/dev/null", "npm i express &> out", "npm i express >> a 2>> b", "npm i express < in &", "npm i express | tail -5", "npm i express # why"] {
            assert_eq!(names(command), ["express"], "{command}");
        }
    }

    #[test]
    fn names_from_another_registry_stay_private() {
        assert!(names("npm i secret-lib --registry https://npm.corp").is_empty());
        assert!(names("pip install -i https://pypi.corp/simple secret-lib").is_empty());
        assert!(names("PIP_INDEX_URL=https://pypi.corp pip install secret-lib").is_empty());
        assert!(names("cargo add secret-lib --registry corp").is_empty());
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join(".npmrc"), "@corp:registry = https://npm.corp/\nregistry=https://registry.npmjs.org/\n").unwrap();
        assert_eq!(in_folder("npm i @corp/secret-lib @types/node left-pad", dir.path()), ["@types/node", "left-pad"]);
        std::fs::create_dir_all(dir.path().join("app")).unwrap();
        std::fs::write(dir.path().join("app/.npmrc"), "registry=https://npm.corp/").unwrap();
        assert!(in_folder("cd app && npm i left-pad", dir.path()).is_empty());
        std::fs::create_dir_all(dir.path().join("home/.config/pip")).unwrap();
        std::fs::write(dir.path().join("home/.config/pip/pip.conf"), "[global]\nindex-url = https://pypi.corp/simple\n").unwrap();
        assert!(in_folder("pip install secret-lib", dir.path()).is_empty());
    }

    #[test]
    fn a_tool_the_project_already_has_is_not_a_download() {
        let dir = tempfile::tempdir().unwrap();
        let bin = dir.path().join("node_modules/.bin");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::write(bin.join("my-tool"), "").unwrap();
        assert!(in_folder("npx my-tool --fix", dir.path()).is_empty());
        assert!(in_folder("cd packages/a && npx my-tool", dir.path()).is_empty(), "found from a folder inside the project");
        assert_eq!(in_folder("npx other-tool", dir.path()), ["other-tool"]);
        assert_eq!(in_folder("npm i my-tool", dir.path()), ["my-tool"], "an install fetches it all the same");
    }

    #[test]
    fn versions_are_split_from_names() {
        let version = |command: &str| install_targets(command, &Local { workspace: Path::new("/x"), home: Path::new("/x") })[0].version.clone();
        assert_eq!(version("npm i express@4.18.2").as_deref(), Some("4.18.2"));
        assert_eq!(version("npm i @scope/pkg@1.0.0").as_deref(), Some("1.0.0"));
        assert_eq!(version("npm i express@latest"), None);
        assert_eq!(version("npm i express@4"), None, "a range, not one version");
        assert_eq!(version("pip install requests[security]==2.32.0").as_deref(), Some("2.32.0"));
        assert_eq!(version("pip install 'requests==2.*'"), None);
        assert_eq!(version("pip install 'requests>=2'"), None);
    }

    fn healthy() -> PackageMetadata {
        PackageMetadata { exists: true, first_published_days_ago: Some(4000), downloads_last_week: Some(50_000), has_repository: true, has_description: true, has_license: true, version_count: 100, versions: vec!["1.0.0".into()], maintainer_count: 5 }
    }

    #[test]
    fn the_text_of_a_here_document_is_no_command() {
        let split = |text: &str| split_commands(text, false).into_iter().map(|c| c.join(" ")).collect::<Vec<_>>();
        assert_eq!(split("cat > README.md <<EOF\nnpm install our-lib\nEOF\nnpm test"), ["cat", "npm test"]);
        assert_eq!(split("cat <<-'END' | tee a\n\tpip install x\n\tEND\nls"), ["cat", "tee a", "ls"]);
        assert_eq!(split("cat <<A <<\"B\"\none\nA\ntwo\nB\nls"), ["cat", "ls"]);
        assert_eq!(split("cat <<EOF\nnpm install x"), ["cat"], "a document with no end takes the rest");
        assert_eq!(split("grep x <<< word\nnpm install y"), ["grep x", "npm install y"], "a here-string is one word");
        for run in ["bash <<EOF\nnpm install y\nEOF", "cat <<EOF | sudo sh\nnpm install y\nEOF"] {
            assert!(split(run).contains(&"npm install y".to_string()), "a shell runs it: {run}");
        }
    }

    #[test]
    fn scoring() {
        let score = |name: &str, m: &PackageMetadata, version: Option<&str>| score_package(name, Registry::Npm, m, version);
        assert_eq!(score("quiet-lib", &healthy(), None).0, Verdict::Safe);
        let (verdict, points, reasons) = score("expres", &PackageMetadata::missing(), None);
        assert_eq!((verdict, points), (Verdict::Hallucinated, 100), "a missing name is refused even when it resembles a real one");
        assert!(reasons.iter().any(|r| r.contains("express")), "and the real one is named: {reasons:?}");
        assert_eq!(score("expres", &healthy(), None).0, Verdict::Suspicious);
        // PyPI has no download count, so years of releases speak for a package there.
        let on_pypi = PackageMetadata { downloads_last_week: None, ..healthy() };
        assert_eq!(score_package("pipx", Registry::PyPi, &on_pypi, None).0, Verdict::Safe);
        assert_eq!(score_package("pipx", Registry::PyPi, &PackageMetadata { first_published_days_ago: Some(200), ..on_pypi.clone() }, None).0, Verdict::Suspicious);
        assert_eq!(score_package("pipx", Registry::PyPi, &PackageMetadata { version_count: 2, ..on_pypi }, None).0, Verdict::Suspicious);
        assert!(find_typosquat("tox", top_names(Registry::PyPi)).is_none_or(|m| m.distance == 1), "two letters of three are another name");
        assert_eq!(score("expres", &PackageMetadata { downloads_last_week: Some(ESTABLISHED_DOWNLOADS), ..healthy() }, None).0, Verdict::Safe);
        let young = PackageMetadata { first_published_days_ago: Some(2), downloads_last_week: Some(12), has_repository: false, version_count: 1, ..healthy() };
        assert_eq!(score("brand-new-thing", &young, None).1, 35 + 20 + 15 + 10);
        let (verdict, _, reasons) = score("quiet-lib", &healthy(), Some("99.0.0"));
        assert_eq!(verdict, Verdict::Safe, "an unpublished version alone stays under the bar");
        assert!(reasons.iter().any(|r| r.contains("99.0.0")));
        for registry in [Registry::Npm, Registry::PyPi, Registry::Crates] {
            assert!(top_names(registry).len() > 40);
            for name in top_names(registry) {
                assert!(find_typosquat(name, top_names(registry)).is_none(), "{name} is popular itself");
            }
        }
    }

    /// Against the real registries. Ignored so CI stays offline:
    /// `cargo test --lib slopguard -- --ignored`.
    #[tokio::test]
    #[ignore = "uses the real registries"]
    async fn live_registries() {
        for (command, want) in [
            ("npm install express", Verdict::Safe),
            ("npm install left-pad", Verdict::Safe),
            ("npm install heron-slopguard-nonexistent-xyzzy", Verdict::Hallucinated),
            ("pip install requests", Verdict::Safe),
            ("pip install heron-slopguard-nonexistent-xyzzy", Verdict::Hallucinated),
            ("cargo add serde", Verdict::Safe),
            ("cargo add rust_decimal", Verdict::Safe),
            ("cargo add heron-slopguard-nonexistent-xyzzy", Verdict::Hallucinated),
        ] {
            let targets = install_targets(command, &Local { workspace: Path::new("/x"), home: Path::new("/x") });
            let results = check_all(&targets).await.unwrap();
            println!("{command}: {}", results[0].explain());
            assert_eq!(results[0].verdict, want, "{command}: {}", results[0].explain());
        }
    }
}

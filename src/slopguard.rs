//! Slopguard: a native guard against slopsquatting, built for AGENT STACK 48.
//!
//! A language model invents a package name that does not exist, an attacker
//! registers that name with malicious code, and a user or an autonomous agent
//! installs it. No bug in the victim code is exploited; the model only has to
//! be wrong once.
//!
//! Heron already gates every tool call by permission. The guard therefore
//! lives in the command path, not in the model prompt: before a shell command
//! runs, install commands are parsed, each package name is checked against
//! the live registry, and the verdict is mapped onto the permission system.
//! HALLUCINATED blocks the command, SUSPICIOUS raises the call to a
//! per-call approval (see `tools::shell::risk`), SAFE proceeds. Every
//! verdict is written to the audit log.
//!
//! This is a Rust port of the standalone slopguard engine
//! (github.com/fernandogarzaaa/slopguard), extended with crates.io. A
//! verdict is always computed from a live registry response; the guard never
//! invents one, and a registry it cannot reach fails closed.

use anyhow::{Context, Result};
use serde_json::Value;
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
    /// The worst of two verdicts wins.
    pub fn worst(self, other: Verdict) -> Verdict {
        let rank = |v: Verdict| match v {
            Verdict::Safe => 0,
            Verdict::Suspicious => 1,
            Verdict::Hallucinated => 2,
        };
        if rank(other) > rank(self) { other } else { self }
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

/// Package managers whose install commands the guard understands, mapped to
/// the subcommands that add named packages and the registry they hit.
fn install_verb(program: &str, args: &[&str]) -> Option<(Registry, usize)> {
    // Returns the registry and the index of the first argument after the verb.
    let sub = args.first().copied().unwrap_or("");
    match program {
        "npm" if matches!(sub, "install" | "i" | "add") => Some((Registry::Npm, 1)),
        "npx" => Some((Registry::Npm, 0)),
        "pnpm" if matches!(sub, "add" | "install" | "i" | "dlx") => Some((Registry::Npm, 1)),
        "yarn" if matches!(sub, "add" | "dlx") => Some((Registry::Npm, 1)),
        "bun" if matches!(sub, "add" | "install" | "i" | "x") => Some((Registry::Npm, 1)),
        "pip" | "pip3" if sub == "install" => Some((Registry::PyPi, 1)),
        "pipx" if matches!(sub, "install" | "run") => Some((Registry::PyPi, 1)),
        "uv" if sub == "add" => Some((Registry::PyPi, 1)),
        "uv" if sub == "pip" && args.get(1) == Some(&"install") => Some((Registry::PyPi, 2)),
        "cargo" if matches!(sub, "add" | "install") => Some((Registry::Crates, 1)),
        _ => None,
    }
}

/// Flags that swallow the next token as their value, per manager family.
fn flag_takes_value(program: &str, flag: &str) -> bool {
    const COMMON: &[&str] = &[
        "--registry", "--index-url", "--extra-index-url", "-i", "--target", "-t", "--prefix",
        "--features", "-F", "--version", "--git", "--path", "--branch", "--tag", "--rev",
        "--python", "-p", "--requirement", "-r", "--constraint", "-c", "--config", "--cache",
        "--root", "--bin", "--example", "--package", "--registry-url",
    ];
    let _ = program;
    COMMON.contains(&flag)
}

/// A token that names a local path, URL, or VCS checkout is not a registry
/// package name, so the guard leaves it to the ordinary permission flow.
fn is_registry_name(token: &str) -> bool {
    !token.is_empty()
        && !token.starts_with(['.', '/', '~'])
        && !token.contains("://")
        && !token.starts_with("git+")
        && !token.starts_with("file:")
        && !token.ends_with(".tgz")
        && !token.ends_with(".whl")
        && !token.ends_with(".tar.gz")
        && !token.contains('\\')
}

/// Split `name@version`, `@scope/name@version`, and `name==version` /
/// `name>=version` / `name[extra]==version` into name and pinned version.
fn split_version(token: &str, registry: Registry) -> (String, Option<String>) {
    match registry {
        Registry::PyPi => {
            // Drop extras: requests[security]==2.32.0 -> requests==2.32.0
            let owned;
            let base = match (token.find('['), token.find(']')) {
                (Some(open), Some(close)) if close > open => {
                    owned = format!("{}{}", &token[..open], &token[close + 1..]);
                    owned.as_str()
                }
                _ => token,
            };
            for op in ["===", "==", ">=", "<=", "~=", "!=", ">", "<"] {
                if let Some((name, version)) = base.split_once(op) {
                    let version = version.trim().trim_end_matches([';', ',']);
                    let pinned = if op == "==" && !version.contains('*') {
                        Some(version.to_string())
                    } else {
                        None
                    };
                    return (name.trim().to_string(), pinned);
                }
            }
            (base.trim().to_string(), None)
        }
        _ => {
            // The version separator is the last '@' that is not the scope '@'.
            if let Some(at) = token.rfind('@') {
                if at > 0 {
                    let (name, version) = token.split_at(at);
                    let version = &version[1..];
                    if !version.is_empty()
                        && version.chars().next().is_some_and(|c| c.is_ascii_digit())
                    {
                        return (name.to_string(), Some(version.to_string()));
                    }
                    return (name.to_string(), None);
                }
            }
            (token.to_string(), None)
        }
    }
}

/// Every package an install command in `command` would fetch from a
/// registry. Handles chained commands (`cd x && npm i foo`), leading
/// environment assignments, `sudo`, and `python -m pip install`.
pub fn install_targets(command: &str) -> Vec<InstallTarget> {
    let mut targets = Vec::new();
    for segment in command.split([';', '\n']) {
        for part in segment.split("&&").flat_map(|s| s.split("||")).flat_map(|s| s.split('|')) {
            targets.extend(segment_targets(part));
        }
    }
    targets.dedup();
    targets
}

fn segment_targets(segment: &str) -> Vec<InstallTarget> {
    let tokens: Vec<&str> = segment
        .split_whitespace()
        .map(|t| t.trim_matches(['"', '\'', '(', ')']))
        .filter(|t| !t.is_empty())
        .collect();
    let mut i = 0;
    // Skip sudo, env assignments, and a leading `python -m`.
    loop {
        match tokens.get(i) {
            Some(&"sudo") => i += 1,
            Some(t) if t.contains('=') && !t.starts_with('-') && t.split('=').next().is_some_and(|k| k.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')) => i += 1,
            Some(t) if (t.starts_with("python") || *t == "py") && tokens.get(i + 1) == Some(&"-m") => i += 2,
            _ => break,
        }
    }
    let Some(program_token) = tokens.get(i) else { return Vec::new() };
    let program = program_token
        .rsplit(['/', '\\'])
        .next()
        .unwrap_or(program_token)
        .trim_end_matches(".exe")
        .trim_end_matches(".cmd");
    let args = &tokens[i + 1..];
    let Some((registry, verb_len)) = install_verb(program, args) else {
        return Vec::new();
    };
    let mut targets = Vec::new();
    let mut j = verb_len;
    while j < args.len() {
        let token = args[j];
        if token.starts_with('-') {
            if flag_takes_value(program, token) && !token.contains('=') {
                j += 1; // skip the flag's value too
            }
            j += 1;
            continue;
        }
        if is_registry_name(token) {
            let (name, version) = split_version(token, registry);
            if !name.is_empty() {
                targets.push(InstallTarget { name, registry, version });
            }
        }
        // npx / pipx run / bun x execute one package; the rest are its args.
        if matches!(program, "npx") || (program == "pipx" && args.first() == Some(&"run")) {
            break;
        }
        j += 1;
    }
    targets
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
    let normalized = normalize(name);
    let mut best: Option<TyposquatMatch> = None;
    for candidate in candidates {
        let target = candidate.to_ascii_lowercase();
        if target == lower {
            continue;
        }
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
                2 => Some((2, "edit-distance-2")),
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

/// Score live registry metadata. Same signals and weights as the original
/// slopguard engine, so a verdict means the same thing in both.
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
            return (Verdict::Suspicious, 75, reasons);
        }
        return (Verdict::Hallucinated, 100, reasons);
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
    if let Some(m) = find_typosquat(name, top_names(registry)) {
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
        .header("User-Agent", "heron-slopguard (AGENT STACK 48)")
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
    name: &str,
    registry: Registry,
) -> Result<PackageMetadata> {
    match registry {
        Registry::Npm => {
            let Some(body) =
                fetch_json(client, &format!("https://registry.npmjs.org/{}", url_escape(name)))
                    .await?
            else {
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
            let mut metadata = PackageMetadata {
                exists: true,
                first_published_days_ago: body
                    .get("time")
                    .and_then(|t| t.get("created"))
                    .and_then(Value::as_str)
                    .and_then(days_ago),
                downloads_last_week: None,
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
            };
            if let Ok(Some(downloads)) = fetch_json(
                client,
                &format!("https://api.npmjs.org/downloads/point/last-week/{}", url_escape(name)),
            )
            .await
            {
                metadata.downloads_last_week =
                    downloads.get("downloads").and_then(Value::as_u64);
            }
            Ok(metadata)
        }
        Registry::PyPi => {
            let Some(body) =
                fetch_json(client, &format!("https://pypi.org/pypi/{}/json", url_escape(name)))
                    .await?
            else {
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
                has_license: info
                    .get("license")
                    .and_then(Value::as_str)
                    .is_some_and(|s| !s.is_empty()),
                version_count: versions.len(),
                versions,
                maintainer_count: usize::from(
                    info.get("maintainer").and_then(Value::as_str).is_some_and(|s| !s.is_empty())
                        || info.get("author").and_then(Value::as_str).is_some_and(|s| !s.is_empty()),
                ),
            })
        }
        Registry::Crates => {
            let Some(body) = fetch_json(
                client,
                &format!("https://crates.io/api/v1/crates/{}", url_escape(name)),
            )
            .await?
            else {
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
                downloads_last_week: None,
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

/// Check one package against its live registry.
pub async fn check_package(target: &InstallTarget) -> Result<CheckResult> {
    let client = reqwest::Client::new();
    check_package_with(&client, target).await
}

async fn check_package_with(client: &reqwest::Client, target: &InstallTarget) -> Result<CheckResult> {
    let metadata = fetch_metadata(client, &target.name, target.registry).await?;
    let (verdict, score, reasons) =
        score_package(&target.name, target.registry, &metadata, target.version.as_deref());
    Ok(CheckResult {
        name: target.name.clone(),
        registry: target.registry,
        verdict,
        score,
        reasons,
    })
}

/// Check every package a command would install. Fails closed: a registry
/// that cannot be reached is an error, never a silent SAFE.
pub async fn check_command(command: &str) -> Result<Vec<CheckResult>> {
    let targets = install_targets(command);
    let client = reqwest::Client::new();
    let mut results = Vec::new();
    for target in &targets {
        results.push(check_package_with(&client, target).await?);
    }
    Ok(results)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn names(command: &str) -> Vec<(String, Registry)> {
        install_targets(command).into_iter().map(|t| (t.name, t.registry)).collect()
    }

    #[test]
    fn parses_install_commands_across_managers() {
        assert_eq!(names("npm install express"), vec![("express".into(), Registry::Npm)]);
        assert_eq!(names("npm i -D typescript @types/node"), vec![
            ("typescript".into(), Registry::Npm),
            ("@types/node".into(), Registry::Npm),
        ]);
        assert_eq!(names("npx create-react-app my-app"), vec![("create-react-app".into(), Registry::Npm)]);
        assert_eq!(names("pnpm add lodash"), vec![("lodash".into(), Registry::Npm)]);
        assert_eq!(names("yarn add react react-dom"), vec![
            ("react".into(), Registry::Npm),
            ("react-dom".into(), Registry::Npm),
        ]);
        assert_eq!(names("bun add zod"), vec![("zod".into(), Registry::Npm)]);
        assert_eq!(names("pip install requests"), vec![("requests".into(), Registry::PyPi)]);
        assert_eq!(names("python3 -m pip install flask==3.0.0"), vec![("flask".into(), Registry::PyPi)]);
        assert_eq!(names("pipx install httpie"), vec![("httpie".into(), Registry::PyPi)]);
        assert_eq!(names("uv add httpx"), vec![("httpx".into(), Registry::PyPi)]);
        assert_eq!(names("cargo add serde tokio"), vec![
            ("serde".into(), Registry::Crates),
            ("tokio".into(), Registry::Crates),
        ]);
        assert_eq!(names("cd app && npm install express && npm test"), vec![("express".into(), Registry::Npm)]);
        assert_eq!(names("sudo pip install requests"), vec![("requests".into(), Registry::PyPi)]);
    }

    #[test]
    fn ignores_non_installs_and_local_targets() {
        assert!(names("npm test").is_empty());
        assert!(names("npm install").is_empty(), "bare install reads package.json");
        assert!(names("pip install -r requirements.txt").is_empty());
        assert!(names("npm install ./local-pkg").is_empty());
        assert!(names("cargo build --release").is_empty());
        assert!(names("ls -la").is_empty());
    }

    #[test]
    fn splits_versions() {
        let t = install_targets("npm install express@4.18.2 @scope/pkg@1.0.0");
        assert_eq!(t[0].version.as_deref(), Some("4.18.2"));
        assert_eq!(t[1].name, "@scope/pkg");
        assert_eq!(t[1].version.as_deref(), Some("1.0.0"));
        let t = install_targets("pip install requests[security]==2.32.0");
        assert_eq!(t[0].name, "requests");
        assert_eq!(t[0].version.as_deref(), Some("2.32.0"));
    }

    #[test]
    fn typosquat_detection() {
        let top = top_names(Registry::Npm);
        assert_eq!(find_typosquat("expres", top).unwrap().target, "express");
        assert!(find_typosquat("express", top).is_none(), "the real name is not a typosquat");
        assert!(find_typosquat("totally-unrelated-name-xyz", top).is_none());
        assert_eq!(levenshtein("kitten", "sitting"), 3);
    }

    fn healthy() -> PackageMetadata {
        PackageMetadata {
            exists: true,
            first_published_days_ago: Some(4000),
            downloads_last_week: Some(10_000_000),
            has_repository: true,
            has_description: true,
            has_license: true,
            version_count: 100,
            versions: vec!["1.0.0".into()],
            maintainer_count: 5,
        }
    }

    #[test]
    fn scoring_matches_the_original_engine() {
        let (v, s, _) = score_package("express", Registry::Npm, &healthy(), None);
        assert_eq!((v, s), (Verdict::Safe, 0));

        let (v, s, r) = score_package("no-such-package-xyzzy", Registry::Npm, &PackageMetadata::missing(), None);
        assert_eq!((v, s), (Verdict::Hallucinated, 100));
        assert!(r[0].contains("not found"));

        let (v, s, r) = score_package("expres", Registry::Npm, &PackageMetadata::missing(), None);
        assert_eq!((v, s), (Verdict::Suspicious, 75));
        assert!(r.iter().any(|x| x.contains("express")));

        let mut young = healthy();
        young.first_published_days_ago = Some(2);
        young.downloads_last_week = Some(12);
        young.has_repository = false;
        young.version_count = 1;
        let (v, s, _) = score_package("brand-new-thing", Registry::Npm, &young, None);
        assert_eq!(v, Verdict::Suspicious);
        assert_eq!(s, 35 + 20 + 15 + 10);

        let (v, _, r) = score_package("express", Registry::Npm, &healthy(), Some("99.0.0"));
        assert_eq!(v, Verdict::Safe, "an unpublished version alone stays under the bar");
        assert!(r.iter().any(|x| x.contains("99.0.0")));
    }

    /// Live registry checks. Ignored by default so CI stays offline; run with
    /// `cargo test --lib slopguard -- --ignored`.
    #[tokio::test]
    #[ignore]
    async fn live_registries() {
        for (command, want) in [
            ("npm install express", Verdict::Safe),
            ("npm install expres", Verdict::Suspicious),
            ("npm install heron-slopguard-nonexistent-xyzzy", Verdict::Hallucinated),
            ("pip install requests", Verdict::Safe),
            ("cargo add serde", Verdict::Safe),
        ] {
            let results = check_command(command).await.unwrap();
            assert_eq!(results[0].verdict, want, "{command}: {}", results[0].explain());
        }
    }
}

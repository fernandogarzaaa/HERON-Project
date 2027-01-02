//! Preparing a release of Heron: the version number in every place that names it, and the notes under
//! their date. A program writes it, never a model, and it ends as changes for the maker to read.
//! Nothing here signs, tags, merges or publishes, and only someone who may push to the published
//! repository gets this far.

use crate::evolution::own_change::{self, Own, MAIN};
use crate::permissions::Effect;
use crate::project_copy;
use crate::tools::{arg_str, schema, FnTool, ToolCtx};
use anyhow::{anyhow, bail, Context, Result};
use serde_json::{json, Value};

pub const TOOL: &str = "prepare_release";

fn numbers(version: &str) -> Option<[u64; 3]> {
    let parts: Vec<u64> = version.split('.').map(|p| p.parse().ok().filter(|_| p == "0" || !p.starts_with(['0', '+']))).collect::<Option<_>>()?;
    parts.try_into().ok()
}

/// The version `Cargo.toml` names.
fn current(cargo: &str) -> Result<&str> {
    cargo.lines().find_map(|l| l.strip_prefix("version = \"")?.strip_suffix('"')).context("Cargo.toml names no version")
}

fn replace_once(text: &str, old: &str, new: &str, path: &str) -> Result<String> {
    if text.matches(old).count() != 1 {
        bail!("{path} does not name the version the way it did, so it has to be changed by hand");
    }
    Ok(text.replacen(old, new, 1))
}

/// The files a release changes, as they will be. `read` gives each as it is. A file git wrote with
/// Windows line endings keeps them.
pub fn plan(version: &str, date: &str, read: &dyn Fn(&str) -> Result<String>) -> Result<Vec<(&'static str, String)>> {
    let windows = std::cell::RefCell::new(Vec::new());
    let plain = |path: &str| {
        let text = read(path)?;
        Ok(if text.contains("\r\n") {
            windows.borrow_mut().push(path.to_string());
            text.replace("\r\n", "\n")
        } else {
            text
        })
    };
    let mut files = changes(version, date, &plain)?;
    for (path, text) in &mut files {
        if windows.borrow().iter().any(|w| w == path) {
            *text = text.replace('\n', "\r\n");
        }
    }
    Ok(files)
}

fn changes(version: &str, date: &str, read: &dyn Fn(&str) -> Result<String>) -> Result<Vec<(&'static str, String)>> {
    let new = numbers(version).with_context(|| format!("\"{}\" is not a version like 0.4.3", crate::util::preview(version, 30)))?;
    let cargo = read("Cargo.toml")?;
    let old = current(&cargo)?.to_string();
    if numbers(&old).is_none_or(|old| new <= old) {
        bail!("the version has to be higher than {old}");
    }
    let log = read("CHANGELOG.md")?;
    let notes = log.split_once("\n## Unreleased\n").map(|(_, rest)| rest.split("\n## ").next().unwrap_or_default().trim()).unwrap_or_default();
    if notes.is_empty() {
        bail!("CHANGELOG.md has nothing under \"Unreleased\", so there is nothing to release");
    }
    let mut out = vec![
        ("Cargo.toml", replace_once(&cargo, &format!("\nversion = \"{old}\"\n"), &format!("\nversion = \"{version}\"\n"), "Cargo.toml")?),
        ("Cargo.lock", replace_once(&read("Cargo.lock")?, &format!("\nname = \"heron\"\nversion = \"{old}\"\n"), &format!("\nname = \"heron\"\nversion = \"{version}\"\n"), "Cargo.lock")?),
        ("CHANGELOG.md", replace_once(&log, "\n## Unreleased\n", &format!("\n## {version} — {date}\n"), "CHANGELOG.md")?),
    ];
    for path in ["scripts/install.sh", "scripts/install.ps1", "README.md"] {
        let text = read(path)?;
        let was = format!("v{old}");
        if !text.contains(&was) {
            bail!("{path} does not name {was}, so it has to be changed by hand");
        }
        out.push((path, text.replace(&was, &format!("v{version}"))));
    }
    Ok(out)
}

/// What is left for the maker after the version change, in order.
pub fn left(version: &str) -> String {
    format!(
        "What is left, and only you can do it:\n\
         1. Look at the changes in that conversation and publish them as a pull request. GitHub runs every test on it.\n\
         2. Merge it.\n\
         3. On your Mac, from that exact commit: packaging/macos/developer-id.sh build, which signs the app and has Apple check it. Try the app, then packaging/macos/developer-id.sh upload.\n\
         4. Push the tag v{version} at the same commit. GitHub checks the signed app and publishes it, and installed copies are offered the update.\n\
         The iPhone app has its own version in ios/Heron/Signing.xcconfig and goes through App Store Connect.\n\
         The steps in full: `my_code` about publishing."
    )
}

/// Why the call is refused before anyone is asked.
pub(crate) fn refusal(ctx: &ToolCtx) -> Option<&'static str> {
    let outside = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst) || ctx.store.kv_get(&format!("tainted:{}", ctx.session_id)).is_some();
    // Not by one of the bots either: not in its own conversation, nor with work handed to it here.
    let by_a_bot = ctx.handed.is_some() || !matches!(crate::agents::bound_agent(&ctx.store, &ctx.session_id), Ok(None)) || crate::agents::agent_is_gone(&ctx.store, &ctx.session_id);
    if outside || by_a_bot || !matches!(ctx.store.session_origin(&ctx.session_id).as_deref(), Some("user")) {
        return Some("a release is prepared only when my maker asks for it in their own conversation with me, with nothing from outside in it");
    }
    if own_change::checkout(&ctx.cfg).is_none() {
        return Some("no copy of my code is set on this computer. The user sets it on the Evolution page");
    }
    None
}

async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
    if let Some(why) = refusal(ctx) {
        bail!(why);
    }
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::SelfEvolution, &crate::capability_gate::target_of(TOOL, args), ctx)?;
    permit.ensure(crate::capability_gate::ActionKind::SelfEvolution)?;
    let version = arg_str(args, "version")?.trim().trim_start_matches('v').to_string();
    let (ctx, date) = (ctx.clone(), chrono::Local::now().format("%Y-%m-%d").to_string());
    tokio::task::spawn_blocking(move || {
        let folder = own_change::checkout(&ctx.cfg).ok_or_else(|| anyhow!("no copy of my code is set on this computer"))?;
        project_copy::may_publish_heron(&folder)?;
        let session = ctx.store.create_session(&format!("Release Heron {version}"), "user")?;
        let made = prepare(&ctx, &session, &folder, &version, &date);
        if made.is_err() {
            let _ = project_copy::discard(&ctx.store, &session, true);
            let _ = ctx.store.delete_session(&session);
        }
        made
    })
    .await?
}

fn prepare(ctx: &ToolCtx, session: &str, folder: &std::path::Path, version: &str, date: &str) -> Result<String> {
    let own = Own::Release { version: version.into(), date: date.into() };
    let copy = project_copy::create_own(&ctx.store, &ctx.cfg, session, folder, &format!("release {version}"), own)?;
    let files = plan(version, date, &|path| std::fs::read_to_string(copy.path.join(path)).with_context(|| format!("reading {path}")))?;
    for (path, text) in &files {
        std::fs::write(copy.path.join(path), text).with_context(|| format!("writing {path}"))?;
    }
    let names: Vec<&str> = files.iter().map(|(p, _)| *p).collect();
    Ok(format!("The version change for {version} is ready in the conversation \"Release Heron {version}\", from the newest code on {MAIN}. It changes {}. Nothing was published, signed or tagged.\n\n{}", names.join(", "), left(version)))
}

pub fn tool() -> FnTool {
    FnTool {
        name: TOOL,
        description: "For Heron's maker only: prepare a new version of Heron. It writes the version number and the dated notes into a separate copy of the code, which the user reads and publishes. It signs, tags, merges and publishes nothing. Call it only when the user asks to release or publish a new version.",
        parameters: schema(json!({"version": {"type": "string", "description": "The new version, such as 0.4.3"}}), &["version"]),
        summary: |a| a.get("version").and_then(Value::as_str).unwrap_or_default().to_string(),
        risk: |_, _| Effect::Privileged,
        detail: Some(|a, _| format!("Prepare version {} of Heron: write the number and today's date into a separate copy of the code. You read it before it goes anywhere. Nothing is published, signed or tagged.", a.get("version").and_then(Value::as_str).unwrap_or_default())),
        untrusted: false,
        target: None,
        run: |a, c| Box::pin(run(a, c)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn repo(path: &str) -> Result<String> {
        // Windows checks files out with its own line endings.
        let text = std::fs::read_to_string(std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join(path))?.replace("\r\n", "\n");
        Ok(if path == "CHANGELOG.md" && !text.contains("\n## Unreleased\n") { text.replacen("# Changelog\n", "# Changelog\n\n## Unreleased\n\n- Something new.\n", 1) } else { text })
    }

    /// On the real files, so that a release that changes how they are written shows here.
    #[test]
    fn a_release_names_its_version_everywhere() {
        let files = plan("99.0.1", "2027-02-03", &repo).unwrap();
        let text = |path: &str| files.iter().find(|(p, _)| *p == path).unwrap().1.clone();
        assert!(text("Cargo.toml").contains("version = \"99.0.1\""));
        assert!(text("Cargo.lock").contains("name = \"heron\"\nversion = \"99.0.1\""));
        assert!(text("CHANGELOG.md").contains("\n## 99.0.1 — 2027-02-03\n") && !text("CHANGELOG.md").contains("## Unreleased"));
        // The same things the release workflow and tests/release_versions.rs look for.
        assert!(text("scripts/install.sh").contains("HERON_VERSION:-v99.0.1}") && text("scripts/install.ps1").contains("else { \"v99.0.1\" }"));
        assert!(text("README.md").contains("/releases/download/v99.0.1/") && !text("README.md").contains(concat!("v", env!("CARGO_PKG_VERSION"))));
        for (path, now) in &files {
            let changed = repo(path).unwrap().lines().zip(now.lines()).filter(|(a, b)| a != b).count();
            // The guide for installing names the version in each of its links.
            assert!(if *path == "README.md" { changed > 2 } else { (1..=2).contains(&changed) }, "{path}: {changed}");
        }
    }

    #[test]
    fn a_release_keeps_windows_line_endings() {
        let windows = |path: &str| repo(path).map(|t| if path == "scripts/install.sh" { t } else { t.replace('\n', "\r\n") });
        let plain = plan("99.0.1", "2027-02-03", &repo).unwrap();
        for ((path, now), (_, unix)) in plan("99.0.1", "2027-02-03", &windows).unwrap().iter().zip(&plain) {
            assert_eq!(*now, if *path == "scripts/install.sh" { unix.clone() } else { unix.replace('\n', "\r\n") }, "{path}");
        }
    }

    #[test]
    fn a_wrong_version_or_no_news_is_no_release() {
        for bad in ["0.0.1", env!("CARGO_PKG_VERSION"), "1.0", "1.0.0-rc", "1.0.0\n", "01.0.0", ""] {
            assert!(plan(bad, "d", &repo).is_err(), "{bad:?}");
        }
        let quiet = |path: &str| repo(path).map(|t| if path == "CHANGELOG.md" { t.replace("\n## Unreleased\n", "\n## Later\n") } else { t });
        assert!(plan("99.0.1", "d", &quiet).unwrap_err().to_string().contains("nothing to release"));
    }
}

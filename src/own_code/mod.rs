//! Heron's own code, for Heron to read: what it is made of, how it is built, published and updated,
//! and every source file of the version that is running.
//!
//! A release carries its source inside the program ([`ARCHIVE`], written by `build.rs`), so an answer
//! is about this version and needs no network and no folder on the computer. A build for development
//! reads the folder it was built from. The source is public, and nothing here reads the owner's data
//! or changes anything. Changing the code is [`crate::evolution::own_change`]'s part.

pub mod release;
// A release uses this only while it is built.
#[cfg_attr(not(debug_assertions), allow(dead_code))]
mod which;

use crate::config::Config;
use crate::permissions::Effect;
use crate::self_model::{line, Ask, Line};
use crate::store::Store;
use crate::tools::{opt_str, schema, FnTool, ToolCtx};
use crate::util::preview;
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::io::Read;

pub const TOOL: &str = "my_code";

/// Where Heron's code is published, and the only place its releases come from.
pub const REPOSITORY: &str = "fernandogarzaaa/HERON-Project";

/// The commit a release was built from. Empty in a build for development.
pub const COMMIT: &str = env!("HERON_COMMIT");

/// Heron's source files in a zip. Empty in a build for development, and in one made outside git.
static ARCHIVE: &[u8] = include_bytes!(concat!(env!("OUT_DIR"), "/own_code.zip"));

const MAX_LINES: usize = 400;
const MAX_BYTES: usize = 24_000;
const MAX_HITS: usize = 50;
const MAX_HITS_A_FILE: usize = 6;
const MAX_LISTED: usize = 300;

// ---------------- the files ----------------

/// Every file with its text, in the order of their paths, until `see` says false.
fn each(see: &mut dyn FnMut(&str, &str) -> bool) -> Result<()> {
    if ARCHIVE.is_empty() {
        return each_in_folder(see);
    }
    each_in_archive(ARCHIVE, see)
}

fn each_in_archive(bytes: &[u8], see: &mut dyn FnMut(&str, &str) -> bool) -> Result<()> {
    let mut zip = zip::ZipArchive::new(std::io::Cursor::new(bytes)).context("reading the code I carry")?;
    for i in 0..zip.len() {
        let mut file = zip.by_index(i)?;
        let (name, mut text) = (file.name()?.into_owned(), String::new());
        file.read_to_string(&mut text)?;
        if !see(&name, &text) {
            break;
        }
    }
    Ok(())
}

#[cfg(not(debug_assertions))]
fn each_in_folder(_: &mut dyn FnMut(&str, &str) -> bool) -> Result<()> {
    bail!("this build of Heron was made without a copy of its code. It is public at https://github.com/{REPOSITORY}")
}

#[cfg(debug_assertions)]
fn each_in_folder(see: &mut dyn FnMut(&str, &str) -> bool) -> Result<()> {
    fn walk(root: &std::path::Path, at: &std::path::Path, out: &mut Vec<String>) {
        for entry in std::fs::read_dir(at).into_iter().flatten().flatten() {
            let Ok(kind) = entry.file_type() else { continue };
            let path = entry.path();
            let name = entry.file_name();
            if kind.is_dir() && !["target", ".git", ".build", "node_modules"].iter().any(|skip| name == *skip) {
                walk(root, &path, out);
            } else if kind.is_file() {
                if let Ok(inside) = path.strip_prefix(root) {
                    out.push(inside.to_string_lossy().replace('\\', "/"));
                }
            }
        }
    }
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR"));
    let mut files = vec![];
    walk(root, root, &mut files);
    files.retain(|f| which::carried(f));
    files.sort();
    for name in files {
        let at = root.join(&name);
        if at.metadata().is_ok_and(|m| m.len() <= which::MAX_FILE) {
            let Ok(text) = std::fs::read_to_string(&at) else { continue };
            if !see(&name, &text) {
                break;
            }
        }
    }
    Ok(())
}

fn text_of(path: &str) -> Result<Option<String>> {
    let mut found = None;
    each(&mut |name, text| {
        if name == path {
            found = Some(text.to_string());
        }
        found.is_none()
    })?;
    Ok(found)
}

/// What a file says it is for: its first comment, or its title.
fn about(path: &str, text: &str) -> String {
    let marks: &[&str] = match path.rsplit('.').next().unwrap_or_default() {
        "rs" => &["//!"],
        "swift" => &["///", "//"],
        "md" => &["#"],
        "sh" | "py" | "yml" | "toml" => &["#", "\"\"\""],
        _ => return String::new(),
    };
    let said = text.lines().take(40).filter(|l| !l.starts_with("#!") && !l.starts_with("// swift-tools-version")).find_map(|l| marks.iter().find_map(|m| l.trim_start().strip_prefix(m)).map(|l| l.trim_start_matches('#').trim()).filter(|l| !l.is_empty()));
    preview(said.unwrap_or_default(), 140)
}

// ---------------- what this version is ----------------

/// The version and the commit, in one phrase.
pub fn version() -> String {
    let commit = match COMMIT {
        "" => "a build for development, with no commit recorded".to_string(),
        c => match c.strip_suffix("-changed") {
            Some(c) => format!("built from commit {} with changes that were not committed", &c[..c.len().min(12)]),
            None => format!("built from commit {}", &c[..c.len().min(12)]),
        },
    };
    format!("Heron {}, {commit}", env!("CARGO_PKG_VERSION"))
}

/// The lines [`crate::self_model::describe`] adds about the code and the changes under way.
pub fn lines(cfg: &Config, store: &Store, ask: Ask<'_>) -> Vec<Line> {
    let mut out = vec![line("code", format!("I am {}. My code is public at github.com/{REPOSITORY}. `{TOOL}` reads it, and how I am built, published and updated.", version()), "build", "own code", None)];
    if let Some(folder) = crate::evolution::own_change::checkout(cfg) {
        let at = if ask.private { String::new() } else { format!(" ({})", folder.display()) };
        out.push(line("code", format!("A copy of my code is set on this computer{at}, so I can offer a change to myself. The user approves each one before it starts, and again before it goes anywhere."), "settings", "evolution.repo_path", None));
    }
    let changes = crate::evolution::own_change::all(store);
    if !changes.is_empty() {
        let shown: Vec<String> = changes.iter().take(6).map(|c| format!("\"{}\": {}", preview(&c.title, 80), c.stage)).collect();
        let text = if ask.private { format!("Changes to my own code that are open: {}.", changes.len()) } else { format!("Changes to my own code that are open: {}.", shown.join("; ")) };
        out.push(line("code", text, "copies", "own code", changes.first().map(|c| c.created_at)));
    }
    out
}

// ---------------- the tool ----------------

pub const TOPICS: [&str; 7] = ["overview", "features", "building", "publishing", "updating", "changes", "changing_myself"];

/// The part of `text` under the heading that is exactly `heading`, up to the next one of its level.
fn section(text: &str, heading: &str) -> String {
    let level = heading.chars().take_while(|c| *c == '#').count();
    let mut lines = text.lines().skip_while(|l| l.trim_end() != heading);
    let first = lines.next().unwrap_or_default();
    let rest = lines.take_while(|l| {
        let n = l.chars().take_while(|c| *c == '#').count();
        n == 0 || n > level || !l[n..].starts_with(' ')
    });
    std::iter::once(first).chain(rest).collect::<Vec<_>>().join("\n").trim().to_string()
}

fn file(path: &str) -> Result<String> {
    text_of(path)?.with_context(|| format!("{path} is not in the code I carry"))
}

fn topic(name: &str) -> Result<String> {
    Ok(match name {
        "overview" => {
            let mut parts = std::collections::BTreeMap::<String, (usize, usize)>::new();
            each(&mut |path, text| {
                let part = path.split('/').next().filter(|_| path.contains('/')).map(|p| format!("{p}/")).unwrap_or_else(|| "(top)".into());
                let count = parts.entry(part).or_default();
                *count = (count.0 + 1, count.1 + text.lines().count());
                true
            })?;
            let counted = parts.iter().map(|(part, (files, lines))| format!("- {part} {files} files, {lines} lines")).collect::<Vec<_>>().join("\n");
            format!("{}\n\nWhat I carry to read:\n{counted}\n\nRead a folder, such as src/, for what each file is for.", section(&file("AGENTS.md")?, "## What is where"))
        }
        "features" => {
            let mut out = vec![];
            each(&mut |path, text| {
                if path.starts_with("docs/features/") {
                    out.push(format!("- {path}: {}", about(path, text)));
                }
                true
            })?;
            format!("My guides, one for each feature. Read the one that fits:\n{}", out.join("\n"))
        }
        "building" => format!(
            "The core is one Rust program (src/). The Mac app is Swift (macos/HeronMac) with that program inside it, put together by packaging/macos/build-app.sh. The iPhone app is in ios/. GitHub runs every test on a pull request (.github/workflows/ci.yml).\n\n{}",
            section(&file("AGENTS.md")?, "## Checks")
        ),
        "publishing" => format!(
            "Only my maker publishes me, by hand. Signing needs Apple's certificate, which is on their Mac and never on GitHub, and a tag that only they may push. No tool of mine signs, tags, merges or publishes. For a maker who asks, `{}` prepares the version change as something they read first.\n\nHow a release goes (docs/apple-signing.md, .github/workflows/release.yml):\n\n{}\n\nThe iPhone app goes through Apple's App Store Connect and Apple's review.",
            release::TOOL,
            section(&file("docs/apple-signing.md")?, "## Release the Mac app")
        ),
        "updating" => format!(
            "I am {}.\n\nOn a Mac, the app looks once a day for a newer version at the address in packaging/macos/Info.plist (SUFeedURL). The user can also choose Check for Updates in the Heron menu. An update is taken only when it carries my maker's signature, and the user says yes to installing it. Then the app is replaced and opened again. I can't start, skip or change an update, and I don't know from here whether a newer version is out.\n\nThe iPhone app is updated by the App Store. On Linux and Windows the user runs the installer again (scripts/install.sh, scripts/install.ps1). The user's data stays where it is. A newer version may change the database's format, and it keeps a copy from before.",
            version()
        ),
        "changes" => {
            let log = file("CHANGELOG.md")?;
            let newest: Vec<&str> = log.split("\n## ").skip(1).take(2).collect();
            format!("What is new, newest first:\n\n## {}", newest.join("\n\n## "))
        }
        "changing_myself" => crate::evolution::own_change::HOW.to_string(),
        other => bail!("there is no topic \"{}\". Topics: {}", preview(other, 40), TOPICS.join(", ")),
    })
}

/// Lines that hold `wanted`, or else the files that share the most words with it.
fn find(wanted: &str) -> Result<String> {
    let phrase = wanted.trim().to_lowercase();
    if phrase.chars().count() < 3 {
        bail!("look for at least three letters");
    }
    let words: Vec<&str> = phrase.split(|c: char| !c.is_alphanumeric() && c != '_').filter(|w| w.len() > 2).collect();
    let (mut hits, mut more, mut near) = (vec![], 0, vec![]);
    each(&mut |path, text| {
        let lower = text.to_lowercase();
        if lower.contains(&phrase) {
            for (n, (number, _)) in lower.lines().enumerate().filter(|(_, l)| l.contains(&phrase)).enumerate() {
                if n < MAX_HITS_A_FILE && hits.len() < MAX_HITS {
                    hits.push(format!("{path}:{}: {}", number + 1, preview(text.lines().nth(number).unwrap_or_default().trim(), 180)));
                } else {
                    more += 1;
                }
            }
        } else if hits.is_empty() && words.len() > 1 {
            let named = path.to_lowercase();
            let about = about(path, text);
            let described = about.to_lowercase();
            let score: usize = words.iter().map(|w| if named.contains(w) { 4 } else if described.contains(w) { 3 } else { usize::from(lower.contains(w)) }).sum();
            if score > words.len() / 2 {
                near.push((score, format!("{path}: {about}")));
            }
        }
        true
    })?;
    if !hits.is_empty() {
        let more = if more > 0 { format!("\n({more} more places)") } else { String::new() };
        return Ok(format!("{}{more}", hits.join("\n")));
    }
    near.sort_by_key(|(score, _)| std::cmp::Reverse(*score));
    if near.is_empty() {
        return Ok(format!("Nothing in my code has \"{}\".", preview(wanted, 80)));
    }
    Ok(format!("No line has exactly that. These files are the closest:\n{}", near.into_iter().take(15).map(|(_, l)| l).collect::<Vec<_>>().join("\n")))
}

fn read(path: &str, from: usize) -> Result<String> {
    let path = path.trim().trim_start_matches("./");
    let folder = if path.is_empty() || path == "." { String::new() } else { format!("{}/", path.trim_end_matches('/')) };
    let (mut whole, mut ends, mut listed, mut folders) = (None, vec![], vec![], std::collections::BTreeMap::<String, usize>::new());
    each(&mut |name, text| {
        if name == path {
            whole = Some(text.to_string());
            return false;
        }
        if name.ends_with(&format!("/{path}")) {
            ends.push((name.to_string(), text.to_string()));
        }
        if let Some(inside) = name.strip_prefix(&folder) {
            match inside.split_once('/') {
                Some((deeper, _)) => *folders.entry(deeper.to_string()).or_default() += 1,
                None => listed.push(format!("{name}: {}", about(name, text))),
            }
        }
        true
    })?;
    let (name, text) = match (whole, ends.len()) {
        (Some(text), _) => (path.to_string(), text),
        (None, _) if !listed.is_empty() || !folders.is_empty() => {
            let folders = folders.iter().map(|(f, n)| format!("{folder}{f}/: {n} files"));
            let all: Vec<String> = folders.chain(listed).collect();
            let more = if all.len() > MAX_LISTED { format!("\n({} more)", all.len() - MAX_LISTED) } else { String::new() };
            return Ok(format!("{}{more}", all.into_iter().take(MAX_LISTED).collect::<Vec<_>>().join("\n")));
        }
        (None, 1) => ends.remove(0),
        (None, 0) => bail!("there is no {} in the code I carry. Use `find`, or read a folder such as src/", preview(path, 120)),
        (None, _) => bail!("several files end that way: {}", ends.iter().take(20).map(|(n, _)| n.as_str()).collect::<Vec<_>>().join(", ")),
    };
    let total = text.lines().count();
    let from = from.max(1);
    let (mut out, mut last) = (format!("{name}, {total} lines\n"), from - 1);
    for (i, l) in text.lines().enumerate().skip(from - 1).take(MAX_LINES) {
        let numbered = format!("{:>5}  {}\n", i + 1, preview_line(l));
        if out.len() + numbered.len() > MAX_BYTES {
            break;
        }
        out.push_str(&numbered);
        last = i + 1;
    }
    if last < total {
        out.push_str(&format!("(it goes on: read again with from = {})", last + 1));
    }
    Ok(out)
}

/// A line as it stands, unless it is packed data.
fn preview_line(l: &str) -> String {
    if l.len() <= 600 { l.to_string() } else { preview(l, 600) }
}

fn answer(args: &Value) -> Result<String> {
    let asked = [opt_str(args, "about"), opt_str(args, "find"), opt_str(args, "read")];
    let [about, wanted, path] = asked.map(|a| a.map(str::trim).filter(|a| !a.is_empty()));
    let said = match (about, wanted, path) {
        (_, _, Some(path)) => read(path, args.get("from").and_then(Value::as_u64).unwrap_or(1) as usize)?,
        (_, Some(wanted), _) => find(wanted)?,
        (about, ..) => topic(about.unwrap_or("overview"))?,
    };
    let mut end = said.len().min(MAX_BYTES + 200);
    while !said.is_char_boundary(end) {
        end -= 1;
    }
    Ok(format!("[{}]\n{}{}", version(), &said[..end], if end < said.len() { "\n(cut here)" } else { "" }))
}

async fn run(args: &Value, _: &ToolCtx) -> Result<String> {
    let args = args.clone();
    // Unpacking everything takes a moment, and other conversations go on meanwhile.
    tokio::task::spawn_blocking(move || answer(&args)).await?
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: TOOL,
            description: "Read your own code: the source of the version that is running, your guides, and how you are built, published and updated. Use it for any question about how you work inside, where something is in your code, what a feature does, what is new, or how to change you, and answer from what it returns, not from memory. Give `about`, `find` or `read`. Read-only.",
            parameters: schema(
                json!({
                    "about": {"type": "string", "enum": TOPICS, "description": "A topic"},
                    "find": {"type": "string", "description": "Words to look for in every file"},
                    "read": {"type": "string", "description": "A file, or a folder such as src/ to see what each file is for"},
                    "from": {"type": "integer", "description": "With `read`: the line to start at"}
                }),
                &[],
            ),
            summary: |a| ["about", "find", "read"].iter().find_map(|k| opt_str(a, k)).unwrap_or("overview").to_string(),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(run(a, c)),
        },
        release::tool(),
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_topic_is_answered_from_the_code() {
        for name in TOPICS {
            let said = topic(name).unwrap_or_else(|e| panic!("{name}: {e:#}"));
            assert!(said.len() > 300, "{name}: {said}");
            assert!(crate::self_model::inner_state_claims(&said).is_empty(), "{name}");
        }
        assert!(topic("overview").unwrap().contains("- src/ "));
        assert!(topic("features").unwrap().contains("docs/features/self-knowledge.md"));
        assert!(topic("building").unwrap().contains("cargo test"));
        assert!(topic("publishing").unwrap().contains("Push the `v*` tag"));
        assert!(topic("everything").is_err());
    }

    /// What the words in [`topic`] say must stay true of the files they speak of.
    #[test]
    fn what_it_says_about_updates_and_releases_is_so() {
        let plist = file("packaging/macos/Info.plist").unwrap();
        assert!(plist.contains("<key>SUFeedURL</key>") && plist.contains(REPOSITORY));
        assert!(plist.contains("<key>SUScheduledCheckInterval</key><integer>86400</integer>"), "once a day");
        assert!(file(".github/workflows/release.yml").unwrap().contains("tags: [\"v*\""));
    }

    #[test]
    fn it_finds_and_reads_its_own_lines() {
        let found = find("pub const TOOL: &str = \"my_code\"").unwrap();
        assert!(found.starts_with("src/own_code/mod.rs:"), "{found}");
        let near = find(&["sandbox", "seatbelt", "profile", "wording"].join(" ")).unwrap();
        assert!(near.contains("src/sandbox.rs"), "{near}");
        assert!(read("src/own_code/mod.rs", 1).unwrap().contains("    1  //! Heron's own code"));
        assert!(read("own_code/which.rs", 1).unwrap().starts_with("src/own_code/which.rs"));
        let folder = read("src/", 1).unwrap();
        assert!(folder.contains("src/self_model.rs: Heron's self-model") && folder.contains("src/evolution/: "), "{folder}");
        assert!(answer(&serde_json::json!({"read": "src/"})).unwrap().ends_with(folder.lines().last().unwrap()), "no file of src/ is left out");
        assert!(read("src/no_such_file.rs", 1).is_err() && read("/etc/passwd", 1).is_err() && read("../secret", 1).is_err());
        let long = read("src/permissions.rs", 10).unwrap();
        assert!(long.contains("   10  ") && !long.contains("\n    9  ") && long.contains("read again with from = "));
    }

    #[test]
    fn a_release_reads_the_archive_it_carries() {
        use std::io::Write;
        let mut zip = zip::ZipWriter::new(std::io::Cursor::new(vec![]));
        for (name, text) in [("AGENTS.md", "# Hi\n"), ("src/a.rs", "//! A.\n")] {
            zip.start_file(name, zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(text.as_bytes()).unwrap();
        }
        let bytes = zip.finish().unwrap().into_inner();
        let mut seen = vec![];
        each_in_archive(&bytes, &mut |n, t| {
            seen.push((n.to_string(), about(n, t)));
            true
        })
        .unwrap();
        assert_eq!(seen, [("AGENTS.md".to_string(), "Hi".to_string()), ("src/a.rs".to_string(), "A.".to_string())]);
    }

    #[test]
    fn only_code_and_guides_are_carried() {
        for yes in ["src/main.rs", "docs/features/calls.md", "macos/HeronMac/Sources/Heron/HeronApp.swift", ".github/workflows/release.yml", "assets/index.html"] {
            assert!(which::carried(yes), "{yes}");
        }
        for no in [".env", "secrets.toml", "src/prices.json", "docs/audits/a.md", "packaging/icons/icon.ico", "notes.md"] {
            assert!(!which::carried(no), "{no}");
        }
    }
}

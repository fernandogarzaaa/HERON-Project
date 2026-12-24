//! Get a plugin's files into memory: from GitHub at one exact commit, from a folder, or from a zip.
//!
//! Nothing is unpacked to disk and nothing is run. Only text files are read, and everything is
//! bounded: a repository of any size ends in a clear refusal, not a full disk.

use anyhow::{anyhow, bail, Context, Result};
use futures_util::StreamExt;
use std::collections::BTreeMap;
use std::io::Read;
use std::path::Path;
use std::time::Duration;

const MAX_DOWNLOAD: usize = 25 * 1024 * 1024;
const MAX_ENTRIES: usize = 6000;
const MAX_TEXT: u64 = 64 * 1024;
const MAX_TOTAL: usize = 12 * 1024 * 1024;
const MAX_DEPTH: usize = 8;

/// The files of a plugin or a collection, by path with `/` between folders. A file that is not text,
/// or is too big, is listed without its content.
pub type Files = BTreeMap<String, Option<String>>;

/// Where a plugin is.
#[derive(Clone, Debug, PartialEq)]
pub enum Place {
    /// A public repository, a folder in it ("" for the top), and a branch, tag or commit ("" for the
    /// default branch).
    GitHub { owner: String, repo: String, folder: String, at: String },
    Folder(std::path::PathBuf),
    /// A zip file, and a folder in it ("" for the top).
    Zip(std::path::PathBuf, String),
}

fn word(text: &str) -> bool {
    !text.is_empty() && text.len() <= 100 && !text.starts_with('.') && text.bytes().all(|b| b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.'))
}

/// A folder inside a plugin's own files: no way up, no absolute path.
pub fn inside(raw: &str) -> Result<String> {
    let clean: Vec<&str> = raw.split('/').filter(|part| !part.is_empty() && *part != ".").collect();
    if raw.contains(['\\', '\0']) || raw.starts_with('/') || clean.contains(&"..") {
        bail!("A plugin named a folder outside itself.");
    }
    Ok(clean.join("/"))
}

impl Place {
    /// Read what the owner typed: `owner/repo`, a github.com address, or a path on this computer.
    pub fn parse(raw: &str) -> Result<Place> {
        let raw = raw.trim();
        if raw.is_empty() {
            bail!("Say where the plugin is: a GitHub address, a folder or a zip file.");
        }
        let path = Path::new(raw);
        let expanded = raw.strip_prefix("~/").and_then(|rest| dirs::home_dir().map(|home| home.join(rest)));
        if path.is_absolute() || expanded.is_some() {
            let path = expanded.unwrap_or_else(|| path.to_path_buf());
            let zip = |path: &Path| matches!(path.extension().and_then(|e| e.to_str()).unwrap_or("").to_ascii_lowercase().as_str(), "zip" | "plugin");
            // One plugin of a zipped collection is shown as a path that goes on inside the zip.
            if let Some(file) = path.ancestors().skip(1).find(|p| zip(p) && p.is_file()) {
                let folder = path.strip_prefix(file)?.to_string_lossy().replace('\\', "/");
                return Ok(Place::Zip(file.to_path_buf(), inside(&folder)?));
            }
            return Ok(if zip(&path) { Place::Zip(path, String::new()) } else { Place::Folder(path) });
        }
        let short = raw.strip_prefix("https://github.com/").or_else(|| raw.strip_prefix("https://www.github.com/")).or_else(|| raw.strip_prefix("github.com/")).unwrap_or(raw);
        if short.contains("://") {
            bail!("Heron can add plugins from github.com, a folder or a zip file.");
        }
        let short = short.split(['?', '#']).next().unwrap_or("").trim_end_matches('/');
        let parts: Vec<&str> = short.split('/').collect();
        let (owner, repo) = match parts.as_slice() {
            [owner, repo, ..] => (*owner, repo.strip_suffix(".git").unwrap_or(repo)),
            _ => bail!("Write it as owner/name, or paste its github.com address."),
        };
        if !word(owner) || !word(repo) {
            bail!("That is not a GitHub repository's address.");
        }
        let (at, folder) = match &parts[2..] {
            [] => (String::new(), String::new()),
            ["tree" | "blob", at, folder @ ..] => (at.to_string(), inside(&folder.join("/"))?),
            _ => bail!("Paste the address of the repository, or of a folder in it."),
        };
        Self::github(owner, repo, &folder, &at)
    }

    pub fn github(owner: &str, repo: &str, folder: &str, at: &str) -> Result<Place> {
        if !word(owner) || !word(repo) || !(at.is_empty() || word(at)) {
            bail!("That is not a GitHub repository's address.");
        }
        Ok(Place::GitHub { owner: owner.into(), repo: repo.into(), folder: inside(folder)?, at: at.into() })
    }

    /// The place, as shown to the owner and as it can be typed again.
    pub fn shown(&self) -> String {
        match self {
            Place::GitHub { owner, repo, folder, at } if folder.is_empty() && at.is_empty() => format!("https://github.com/{owner}/{repo}"),
            Place::GitHub { owner, repo, folder, at } => format!("https://github.com/{owner}/{repo}/tree/{}/{folder}", if at.is_empty() { "HEAD" } else { at }).trim_end_matches('/').to_string(),
            Place::Zip(path, folder) if !folder.is_empty() => format!("{}/{folder}", path.display()),
            Place::Folder(path) | Place::Zip(path, _) => path.display().to_string(),
        }
    }
}

/// A response's body, refused once it passes `max`.
pub async fn capped(answer: reqwest::Response, max: usize) -> Result<Vec<u8>> {
    let mut body = Vec::new();
    let mut stream = answer.bytes_stream();
    while let Some(chunk) = stream.next().await {
        let chunk = chunk.map_err(|_| anyhow!("The download stopped before it was complete."))?;
        if body.len() + chunk.len() > max {
            bail!("That download is bigger than Heron will take on ({} MB).", max / 1024 / 1024);
        }
        body.extend_from_slice(&chunk);
    }
    Ok(body)
}

fn wanted(path: &str) -> bool {
    let name = path.rsplit('/').next().unwrap_or("").to_ascii_lowercase();
    [".md", ".json", ".txt", ".yaml", ".yml", ".csv"].iter().any(|ext| name.ends_with(ext))
}

fn take(files: &mut Files, total: &mut usize, path: String, size: u64, read: impl FnOnce() -> Result<Vec<u8>>) -> Result<()> {
    if files.len() >= MAX_ENTRIES {
        bail!("That has more than {MAX_ENTRIES} files, which is more than Heron will look through. Point at the plugin's own folder.");
    }
    let text = if wanted(&path) && size <= MAX_TEXT { String::from_utf8(read()?).ok() } else { None };
    *total += text.as_ref().map_or(0, String::len);
    if *total > MAX_TOTAL {
        bail!("That holds more text than Heron will look through. Point at the plugin's own folder.");
    }
    files.insert(path, text);
    Ok(())
}

/// Read a zip in memory. With `skip_top`, the one folder GitHub puts everything in is left off.
/// `folder` limits what is read to one plugin of a large repository.
pub fn unzip(bytes: &[u8], skip_top: bool, folder: &str) -> Result<Files> {
    let mut zip = zip::ZipArchive::new(std::io::Cursor::new(bytes)).map_err(|_| anyhow!("That is not a zip file Heron can read."))?;
    let (mut files, mut total) = (Files::new(), 0);
    let marketplace = ".claude-plugin/marketplace.json";
    for i in 0..zip.len() {
        let entry = zip.by_index(i).map_err(|_| anyhow!("That zip file is damaged."))?;
        // A link in a zip can point anywhere. Only plain files are read.
        if !entry.is_file() || entry.is_symlink() {
            continue;
        }
        let raw = entry.name().map_err(|_| anyhow!("That zip file is damaged."))?.to_string();
        let path = if skip_top { raw.split_once('/').map(|(_, rest)| rest).unwrap_or("") } else { raw.as_str() };
        let path = inside(path)?;
        let in_folder = folder.is_empty() || path == marketplace || path.strip_prefix(folder).is_some_and(|rest| rest.starts_with('/'));
        if path.is_empty() || !in_folder {
            continue;
        }
        let size = entry.size();
        take(&mut files, &mut total, path, size, || {
            // The size in the listing is the archive's claim, so the read is bounded too.
            let mut out = Vec::new();
            entry.take(MAX_TEXT + 1).read_to_end(&mut out).map_err(|_| anyhow!("That zip file is damaged."))?;
            if out.len() as u64 > MAX_TEXT {
                bail!("That zip file is damaged.");
            }
            Ok(out)
        })?;
    }
    Ok(files)
}

fn walk(root: &Path, dir: &Path, depth: usize, files: &mut Files, total: &mut usize) -> Result<()> {
    let mut entries: Vec<_> = std::fs::read_dir(dir).with_context(|| format!("Heron cannot read {}", dir.display()))?.flatten().collect();
    entries.sort_by_key(|e| e.file_name());
    for entry in entries {
        // `file_type` does not follow links, so a link out of the folder is never read.
        let kind = entry.file_type()?;
        let path = entry.path();
        let name = entry.file_name();
        if kind.is_dir() {
            if depth < MAX_DEPTH && !matches!(name.to_str(), Some(".git" | "node_modules" | "target" | ".venv")) {
                walk(root, &path, depth + 1, files, total)?;
            }
        } else if kind.is_file() {
            let Some(relative) = path.strip_prefix(root).ok().and_then(|p| p.to_str()) else { continue };
            let size = entry.metadata()?.len();
            take(files, total, relative.replace('\\', "/"), size, || {
                let mut out = Vec::new();
                std::fs::File::open(&path)?.take(MAX_TEXT + 1).read_to_end(&mut out)?;
                Ok(out)
            })?;
        }
    }
    Ok(())
}

/// The files at a place, and the exact commit they are from (empty for a folder or a zip).
pub async fn fetch(place: &Place, home: &Path) -> Result<(Files, String)> {
    match place {
        Place::GitHub { owner, repo, folder, at } => {
            let http = crate::mcp::public_client(reqwest::Client::builder())
                .redirect(reqwest::redirect::Policy::none())
                .connect_timeout(Duration::from_secs(10))
                .timeout(Duration::from_secs(90))
                .user_agent("HERON")
                .build()?;
            let at = if at.is_empty() { "HEAD" } else { at };
            let answer = http
                .get(format!("https://api.github.com/repos/{owner}/{repo}/commits/{at}"))
                .header("accept", "application/vnd.github.sha")
                .send()
                .await
                .map_err(|_| anyhow!("GitHub could not be reached."))?;
            match answer.status().as_u16() {
                200 => {}
                403 | 429 => bail!("GitHub is asking Heron to slow down. Try again in an hour."),
                _ => bail!("GitHub has no public repository at that address."),
            }
            let commit = String::from_utf8(capped(answer, 1024).await?).unwrap_or_default().trim().to_string();
            if commit.len() != 40 || !commit.bytes().all(|b| b.is_ascii_hexdigit()) {
                bail!("GitHub's answer was not readable.");
            }
            let answer = http.get(format!("https://codeload.github.com/{owner}/{repo}/zip/{commit}")).send().await.map_err(|_| anyhow!("GitHub could not be reached."))?;
            if !answer.status().is_success() {
                bail!("GitHub did not hand over that repository.");
            }
            let bytes = capped(answer, MAX_DOWNLOAD).await?;
            let folder = folder.clone();
            let files = tokio::task::spawn_blocking(move || unzip(&bytes, true, &folder)).await??;
            Ok((files, commit))
        }
        Place::Folder(path) => {
            let (path, home) = (path.clone(), home.to_path_buf());
            let files = tokio::task::spawn_blocking(move || {
                let root = dunce::canonicalize(&path).map_err(|_| anyhow!("There is no folder at {}.", path.display()))?;
                if !root.is_dir() {
                    bail!("There is no folder at {}.", path.display());
                }
                // HERON's own folder holds conversations and settings, not plugins.
                let own = dunce::canonicalize(&home).unwrap_or(home);
                if root.starts_with(&own) || own.starts_with(&root) {
                    bail!("Choose the plugin's own folder.");
                }
                let (mut files, mut total) = (Files::new(), 0);
                walk(&root, &root, 0, &mut files, &mut total)?;
                Ok(files)
            })
            .await??;
            Ok((files, String::new()))
        }
        Place::Zip(path, _) => {
            let path = path.clone();
            let files = tokio::task::spawn_blocking(move || {
                let mut bytes = Vec::new();
                std::fs::File::open(&path).map_err(|_| anyhow!("There is no file at {}.", path.display()))?.take(MAX_DOWNLOAD as u64 + 1).read_to_end(&mut bytes)?;
                if bytes.len() > MAX_DOWNLOAD {
                    bail!("That file is bigger than Heron will take on ({} MB).", MAX_DOWNLOAD / 1024 / 1024);
                }
                unzip(&bytes, false, "").map(lift_single_folder)
            })
            .await??;
            Ok((files, String::new()))
        }
    }
}

/// A zipped folder has everything one level down. Read it as if the folder itself had been given.
fn lift_single_folder(files: Files) -> Files {
    let tops: std::collections::BTreeSet<&str> = files.keys().filter(|p| !p.starts_with("__MACOSX/")).map(|p| p.split_once('/').map_or("", |(top, _)| top)).collect();
    let Some(top) = tops.iter().next().filter(|top| tops.len() == 1 && !top.is_empty() && !matches!(**top, ".claude-plugin" | "skills" | "commands")).map(|top| format!("{top}/")) else {
        return files;
    };
    files.into_iter().filter_map(|(path, text)| Some((path.strip_prefix(&top)?.to_string(), text))).collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Write;

    #[test]
    fn a_source_is_github_a_folder_or_a_zip_and_nothing_else() {
        let gh = |folder: &str, at: &str| Place::GitHub { owner: "acme".into(), repo: "tools".into(), folder: folder.into(), at: at.into() };
        for raw in ["acme/tools", "https://github.com/acme/tools", "github.com/acme/tools.git", "https://github.com/acme/tools/?tab=readme"] {
            assert_eq!(Place::parse(raw).unwrap(), gh("", ""), "{raw}");
        }
        assert_eq!(Place::parse("https://github.com/acme/tools/tree/main/plugins/sales").unwrap(), gh("plugins/sales", "main"));
        // An absolute path is written differently on Windows.
        let here = std::env::temp_dir();
        assert!(matches!(Place::parse(here.join("x.plugin").to_str().unwrap()).unwrap(), Place::Zip(_, _)));
        assert!(matches!(Place::parse(here.join("x").to_str().unwrap()).unwrap(), Place::Folder(_)));
        for bad in ["", "acme", "https://evil.example/acme/tools", "https://github.com/acme/tools/tree/main/../../x", "acme/..", "acme/tools/settings", "https://github.com/ac me/tools"] {
            assert!(Place::parse(bad).is_err(), "{bad}");
        }
    }

    fn zip_of(entries: &[(&str, &str)]) -> Vec<u8> {
        let mut out = std::io::Cursor::new(Vec::new());
        let mut zip = zip::ZipWriter::new(&mut out);
        for (name, text) in entries {
            zip.start_file(*name, zip::write::SimpleFileOptions::default()).unwrap();
            zip.write_all(text.as_bytes()).unwrap();
        }
        zip.finish().unwrap();
        out.into_inner()
    }

    #[test]
    fn a_plugin_inside_a_zipped_collection_is_found_again_by_its_shown_path() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("all.zip");
        std::fs::write(&file, zip_of(&[("sales/skills/a/SKILL.md", "hello")])).unwrap();
        let place = Place::Zip(file.clone(), "plugins/sales".into());
        assert_eq!(Place::parse(&place.shown()).unwrap(), place);
        assert!(Place::parse(&format!("{}/../../etc", file.display())).is_err());
    }

    #[test]
    fn a_zip_is_read_in_memory_and_cannot_reach_outside_itself() {
        let bytes = zip_of(&[("repo-abc/skills/a/SKILL.md", "hello"), ("repo-abc/logo.png", "binary"), ("repo-abc/other/x.md", "other")]);
        let files = unzip(&bytes, true, "").unwrap();
        assert_eq!(files["skills/a/SKILL.md"].as_deref(), Some("hello"));
        assert_eq!(files["logo.png"], None, "a file that is not text is only listed");
        assert_eq!(unzip(&bytes, true, "other").unwrap().keys().collect::<Vec<_>>(), ["other/x.md"]);
        assert!(unzip(&zip_of(&[("../../escape.md", "x")]), false, "").is_err());
        assert!(unzip(b"not a zip", false, "").is_err());
        let big = "x".repeat(MAX_TEXT as usize + 1);
        assert_eq!(unzip(&zip_of(&[("big.md", &big)]), false, "").unwrap()["big.md"], None);
        let lifted = lift_single_folder(unzip(&zip_of(&[("sales/.claude-plugin/plugin.json", "{}"), ("sales/skills/a/SKILL.md", "a")]), false, "").unwrap());
        assert!(lifted.contains_key("skills/a/SKILL.md"));
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn a_folder_is_read_without_following_links_out_of_it() {
        let dir = tempfile::tempdir().unwrap();
        let (home, plugin) = (dir.path().join("home"), dir.path().join("plugin"));
        std::fs::create_dir_all(plugin.join("skills/a")).unwrap();
        std::fs::create_dir_all(&home).unwrap();
        std::fs::write(dir.path().join("secret.md"), "secret").unwrap();
        std::fs::write(plugin.join("skills/a/SKILL.md"), "hello").unwrap();
        std::os::unix::fs::symlink(dir.path().join("secret.md"), plugin.join("skills/a/link.md")).unwrap();
        let (files, commit) = fetch(&Place::Folder(plugin), &home).await.unwrap();
        assert_eq!(files.keys().collect::<Vec<_>>(), ["skills/a/SKILL.md"]);
        assert!(commit.is_empty());
        assert!(fetch(&Place::Folder(home.clone()), &home).await.is_err());
        assert!(fetch(&Place::Folder(dir.path().to_path_buf()), &home).await.is_err());
    }
}

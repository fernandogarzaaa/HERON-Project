//! Keeping the index like the folders: what is new or changed is read, what is gone is dropped, and
//! what Heron must not read is left out. One pass at a time for each Heron folder.

use super::extract::{self, Kind};
use super::{passages, secrets, Index, SOURCE};
use crate::config::Config;
use crate::permissions::{classify_path, Effect, ReadRoots};
use crate::store::Store;
use anyhow::Result;
use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Arc, LazyLock, Mutex};

/// The most files taken from one folder.
const MAX_FILES: usize = 20_000;
const MAX_DEPTH: usize = 16;
/// Folders macOS shows as one thing. What is inside is not the owner's documents.
const BUNDLES: &[&str] = &["app", "photoslibrary", "musiclibrary", "tvlibrary", "bundle", "framework", "xcodeproj", "xcworkspace", "sparsebundle"];
const TOO_LARGE: &str = "It is too large";
const NOT_READ: &str = "Heron can't read this kind of file yet";
const IN_CLOUD: &str = "It is in iCloud and not on this Mac";
const NO_ACCESS: &str = "Heron isn't allowed to open it";

/// How far a pass has come.
#[derive(Debug, Clone, Default, PartialEq, serde::Serialize)]
pub struct Progress {
    pub done: usize,
    pub total: usize,
}

#[derive(Default)]
struct State {
    pass: Mutex<()>,
    progress: Mutex<Option<Progress>>,
}

fn state(home: &Path) -> Arc<State> {
    static STATES: LazyLock<Mutex<HashMap<PathBuf, Arc<State>>>> = LazyLock::new(Default::default);
    STATES.lock().unwrap_or_else(|e| e.into_inner()).entry(home.to_path_buf()).or_default().clone()
}

/// The pass that is running, if one is.
pub fn progress(home: &Path) -> Option<Progress> {
    state(home).progress.lock().unwrap_or_else(|e| e.into_inner()).clone()
}

/// Why a folder cannot be picked, in words for the owner. None: it can.
pub fn refusal(folder: &Path, workspace: &Path, cfg: &Config) -> Option<&'static str> {
    if !folder.is_dir() {
        return Some("Heron could not find that folder. Check the path and try again.");
    }
    if folder.parent().is_none() || dirs::home_dir().is_some_and(|home| home.starts_with(folder)) {
        return Some("That is too much at once. Pick a folder inside it, such as Documents.");
    }
    if matches!(classify_path(folder, workspace, cfg, false), Effect::Refused | Effect::SensitiveRead) {
        return Some("That folder holds keys, passwords or Heron's own data, so Heron will not index it.");
    }
    None
}

/// A file as the last look at it found it.
struct Seen {
    path: String,
    name: String,
    stamp: String,
    size: u64,
    modified: i64,
    in_cloud: bool,
}

fn look(folder: &Path, path: &Path) -> Option<Seen> {
    // Not followed: a link may lead out of the folder the owner picked.
    let meta = std::fs::symlink_metadata(path).ok().filter(|m| m.is_file())?;
    let since = meta.modified().ok().and_then(|m| m.duration_since(std::time::UNIX_EPOCH).ok()).unwrap_or_default();
    #[cfg(target_os = "macos")]
    let in_cloud = {
        use std::os::macos::fs::MetadataExt;
        const SF_DATALESS: u32 = 0x4000_0000;
        meta.st_flags() & SF_DATALESS != 0
    };
    #[cfg(not(target_os = "macos"))]
    let in_cloud = false;
    Some(Seen {
        path: path.to_str()?.to_string(),
        name: path.strip_prefix(folder).ok()?.to_str()?.replace('\\', "/"),
        stamp: format!("{}:{}:{}:{in_cloud}", extract::VERSION, meta.len(), since.as_nanos()),
        size: meta.len(),
        modified: since.as_secs() as i64,
        in_cloud,
    })
}

fn extension(path: &Path) -> String {
    path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase()
}

/// Read one file into the index, or note why not. The knowledge row beside it is what "Learn from
/// it" reads, so it follows the same rules.
fn read_blocks(cfg: &Config, folder: &str, seen: &Seen) -> std::result::Result<Vec<extract::Block>, &'static str> {
    let path = Path::new(&seen.path);
    let ext = extension(path);
    match classify_path(path, Path::new(folder), cfg, false) {
        Effect::Refused | Effect::SensitiveRead => return Err(secrets::IN_PLACE),
        _ => {}
    }
    if secrets::in_name(&seen.name) {
        return Err(secrets::IN_NAME);
    }
    let kind = Kind::of(&ext).ok_or(NOT_READ)?;
    if seen.in_cloud {
        return Err(IN_CLOUD);
    }
    if seen.size > kind.max_bytes() {
        return Err(TOO_LARGE);
    }
    let bytes = std::fs::read(path).map_err(|_| NO_ACCESS)?;
    let blocks = extract::read_apart(kind, &ext, bytes).map_err(|why| why.words())?;
        // Looked at as one text: a table's column names stand rows above its passwords.
    let whole = blocks.iter().map(|b| b.text.as_str()).collect::<Vec<_>>().join("\n");
    if secrets::in_text(&whole) { Err(secrets::IN_TEXT) } else { Ok(blocks) }
}

#[derive(serde::Serialize)]
#[serde(tag = "status", rename_all = "snake_case")]
pub enum Citation {
    Current { place: String, quote: String },
    Moved { place: String, quote: String },
    Changed,
    Missing,
    Unavailable,
}

/// The file is where its folder shows it: no link inside the folder leads elsewhere. The folder is
/// compared by its real path, so how the owner spelled it (through a link, or a Windows `\\?\` or
/// short name) does not hide its files.
fn in_place(folder: &Path, path: &Path) -> bool {
    let (Ok(real), Ok(rest)) = (dunce::canonicalize(folder), path.strip_prefix(folder)) else { return false };
    dunce::canonicalize(path).is_ok_and(|p| p == real.join(rest))
}

pub(super) fn available(cfg: &Config, index: &Index, hit: &super::index::Hit) -> bool {
    let path = Path::new(&hit.path);
    let folder = Path::new(&hit.folder);
    if !cfg.sources.folders.contains(&hit.folder) || !in_place(folder, path) {
        return false;
    }
    look(folder, path).is_some_and(|seen| {
        !seen.in_cloud
            && !matches!(classify_path(path, folder, cfg, false), Effect::Refused | Effect::SensitiveRead)
            && index.matches_passage(hit, &seen.stamp).unwrap_or(false)
    })
}

pub fn check_citation(cfg: &Config, hit: &super::index::Hit) -> Citation {
    let folder = Path::new(&hit.folder);
    let path = Path::new(&hit.path);
    if hit.text.is_empty() || !cfg.sources.folders.contains(&hit.folder) || !path.starts_with(folder) || !folder.is_dir() {
        return Citation::Unavailable;
    }
    if std::fs::symlink_metadata(path).is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound) {
        return Citation::Missing;
    }
    let stable = || in_place(folder, path);
    let Some(seen) = look(folder, path).filter(|_| stable()) else { return Citation::Unavailable };
    let Ok(blocks) = read_blocks(cfg, &hit.folder, &seen) else { return Citation::Unavailable };
    if !stable() || look(folder, path).is_none_or(|after| after.stamp != seen.stamp) {
        return Citation::Unavailable;
    }
    match passages::locate(&blocks, &hit.heading, &hit.text) {
        None => Citation::Changed,
        Some(place) if place == hit.place => Citation::Current { place, quote: hit.text.clone() },
        Some(place) => Citation::Moved { place, quote: hit.text.clone() },
    }
}

fn take(store: &Store, cfg: &Config, index: &mut Index, folder: &str, seen: &Seen) -> Result<bool> {
    match read_blocks(cfg, folder, seen) {
        Ok(blocks) => {
            index.put(folder, &seen.path, &seen.name, &seen.stamp, &passages::cut(&blocks))?;
            let mut excerpt = String::new();
            for block in &blocks {
                excerpt.push_str(&block.text);
                excerpt.push('\n');
                if excerpt.len() > 16_000 {
                    break;
                }
            }
            let excerpt: String = excerpt.trim_end().chars().take(4_000).collect();
            store.upsert_knowledge(SOURCE, &seen.path, &seen.name, &excerpt, seen.modified)?;
            Ok(true)
        }
        Err(why) => {
            index.leave_out(folder, &seen.path, &seen.name, &seen.stamp, why)?;
            store.remove_knowledge(SOURCE, &seen.path)?;
            Ok(false)
        }
    }
}

/// Look again at files a search found. True when one had changed or was gone, so the search is out
/// of date.
pub fn refresh<'a>(store: &Store, cfg: &Config, index: &mut Index, paths: impl Iterator<Item = &'a str>) -> Result<bool> {
    let paths: HashSet<&str> = paths.collect();
    let mut changed = false;
    for path in paths {
        let Some((folder, _)) = index.place_of(path)? else { continue };
        // Settings may have changed since the last pass: a folder removed, or a place now refused.
        let allowed = cfg.sources.folders.contains(&folder) && !matches!(classify_path(Path::new(path), Path::new(&folder), cfg, false), Effect::Refused | Effect::SensitiveRead);
        match look(Path::new(&folder), Path::new(path)).filter(|_| allowed) {
            Some(seen) if index.stamp(path)?.as_deref() == Some(seen.stamp.as_str()) => continue,
            Some(seen) => {
                take(store, cfg, index, &folder, &seen)?;
            }
            // Its disk may only be unplugged. The next pass finds out; this answer goes without it.
            None => index.drop_file(path)?,
        }
        changed = true;
    }
    Ok(changed)
}

/// Make the index like the folders in the settings. `folders` is asked again as it goes, so one the
/// owner removes meanwhile is not read further. Returns how many files were read or read again.
pub fn run(store: &Store, cfg: &Config, folders: &dyn Fn() -> Vec<String>) -> Result<usize> {
    let state = state(&cfg.home);
    let _pass = state.pass.lock().unwrap_or_else(|e| e.into_inner());
    let selected = folders();
    if selected.is_empty() && Index::existing(&cfg.home)?.is_none() {
        store.clear_knowledge(SOURCE)?;
        return Ok(0);
    }
    struct Clear<'a>(&'a State);
    impl Drop for Clear<'_> {
        fn drop(&mut self) {
            *self.0.progress.lock().unwrap_or_else(|e| e.into_inner()) = None;
        }
    }
    let _clear = Clear(&state);
    let set = |done, total| *state.progress.lock().unwrap_or_else(|e| e.into_inner()) = Some(Progress { done, total });
    set(0, 0);

    let mut index = Index::open(&cfg.home)?;
    let mut read = 0;
    let mut away: Vec<String> = vec![];
    for folder in &selected {
        // Unplugged, renamed or not allowed: what is known stays until it can be looked at again.
        let Some((found, complete)) = files_in(Path::new(folder), cfg) else {
            away.push(folder.clone());
            continue;
        };
        let mut here = HashSet::new();
        let total = found.len();
        for (done, path) in found.iter().enumerate() {
            if done % 20 == 0 {
                set(done, total);
                if !folders().contains(folder) {
                    break;
                }
            }
            let Some(seen) = look(Path::new(folder), path) else { continue };
            here.insert(seen.path.clone());
            // A folder inside another picked folder: the first one keeps its files.
            let known = index.place_of(&seen.path)?.is_some_and(|(owner, _)| &owner == folder || selected.contains(&owner));
            if known && index.stamp(&seen.path)?.as_deref() == Some(seen.stamp.as_str()) {
                // Files Heron must not read are judged on every pass, not only when they change.
                let refused = matches!(classify_path(path, Path::new(folder), cfg, false), Effect::Refused | Effect::SensitiveRead);
                if !(refused && index.is_ready(&seen.path)?) {
                    continue;
                }
            }
            read += take(store, cfg, &mut index, folder, &seen)? as usize;
        }
        for path in index.paths_in(folder)? {
            let gone = std::fs::symlink_metadata(&path).is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound);
            if !here.contains(&path) && (gone || complete) {
                index.drop_file(&path)?;
            }
        }
    }
    let now = folders();
    for folder in index.folders()?.into_iter().filter(|f| !now.contains(f)) {
        index.drop_folder(&folder)?;
    }
    // What "Learn from it" may read is what the index has, and nothing older.
    for path in store.knowledge_refs(SOURCE)? {
        if !index.is_ready(&path)? && !away.iter().any(|f| Path::new(&path).starts_with(f)) {
            store.remove_knowledge(SOURCE, &path)?;
        }
    }
    // A conversation deletes its own marks. This catches any that ended another way.
    for session in index.sessions_before(crate::util::now_ts() - 7 * 86_400)? {
        if store.session_origin(&session).is_none() {
            index.forget_session(&session)?;
        }
    }
    Ok(read)
}

/// The documents in a folder, and whether all of it could be seen. None: the folder cannot be opened.
fn files_in(folder: &Path, cfg: &Config) -> Option<(Vec<PathBuf>, bool)> {
    std::fs::read_dir(folder).ok()?;
    let roots = ReadRoots::of(cfg);
    let walk = ignore::WalkBuilder::new(folder)
        .max_depth(Some(MAX_DEPTH))
        .hidden(true)
        .filter_entry(move |e| {
            let is_dir = e.file_type().is_some_and(|t| t.is_dir());
            roots.refused(e.path()).is_none() && !(is_dir && e.depth() > 0 && (BUNDLES.contains(&extension(e.path()).as_str()) || e.file_name() == "node_modules"))
        })
        .build();
    let mut complete = true;
    let mut out = vec![];
    for entry in walk {
        let Ok(entry) = entry else {
            complete = false;
            continue;
        };
        let ext = extension(entry.path());
        if entry.file_type().is_some_and(|t| t.is_file()) && (Kind::of(&ext).is_some() || Kind::is_unreadable(&ext)) {
            out.push(entry.into_path());
        }
        if out.len() >= MAX_FILES {
            complete = false;
            break;
        }
    }
    Some((out, complete))
}

/// [`run`], off the async threads, with the app's settings as they are at each moment.
pub async fn run_for(app: &crate::app::App) -> Result<usize> {
    let live = app.config_reader();
    let store = app.store.clone();
    let cfg = app.cfg();
    tokio::task::spawn_blocking(move || run(&store, &cfg, &|| live().sources.folders.clone())).await?
}

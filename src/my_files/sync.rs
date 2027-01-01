//! Keeping the index like the folders: what is new or changed is read, what is gone is dropped, and
//! what Heron must not read is left out. One pass at a time for each Heron folder.

use super::extract::{self, Kind};
use super::{passages, secrets, Index, SOURCE};
use crate::config::Config;
use crate::permissions::{classify_path, Effect, ReadRoots};
use crate::store::Store;
use anyhow::Result;
use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, LazyLock, Mutex};

/// The most files taken from one folder.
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
    startup_checked: AtomicBool,
    pass: Mutex<()>,
    progress: Mutex<Option<Progress>>,
}

fn state(home: &Path) -> Arc<State> {
    static STATES: LazyLock<Mutex<HashMap<PathBuf, Arc<State>>>> = LazyLock::new(Default::default);
    STATES.lock().unwrap_or_else(|e| e.into_inner()).entry(home.to_path_buf()).or_default().clone()
}

/// The pass that is running, if one is.
pub(crate) async fn startup_scan_due(cfg: &Config) -> bool {
    if cfg.sources.folders.is_empty() || state(&cfg.home).startup_checked.swap(true, Ordering::Relaxed) {
        return false;
    }
    let (home, folders) = (cfg.home.clone(), cfg.sources.folders.clone());
    tokio::task::spawn_blocking(move || match Index::existing(&home) {
        Ok(Some(index)) => index.pending_scan(&folders).unwrap_or(true),
        _ => true,
    })
    .await
    .unwrap_or(true)
}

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
    linked: bool,
}

#[cfg(windows)]
fn windows_stamp(file: &std::fs::File) -> Option<(String, bool)> {
    use std::os::windows::io::AsRawHandle;
    use windows_sys::Win32::Storage::FileSystem::{
        FileBasicInfo, GetFileInformationByHandle, GetFileInformationByHandleEx, BY_HANDLE_FILE_INFORMATION,
        FILE_ATTRIBUTE_REPARSE_POINT, FILE_BASIC_INFO,
    };
    let mut info = std::mem::MaybeUninit::<BY_HANDLE_FILE_INFORMATION>::uninit();
    if unsafe { GetFileInformationByHandle(file.as_raw_handle() as _, info.as_mut_ptr()) } == 0 {
        return None;
    }
    let info = unsafe { info.assume_init() };
    let id = (u64::from(info.nFileIndexHigh) << 32) | u64::from(info.nFileIndexLow);
    let mut basic = std::mem::MaybeUninit::<FILE_BASIC_INFO>::uninit();
    let size = std::mem::size_of::<FILE_BASIC_INFO>() as u32;
    let changed = if unsafe { GetFileInformationByHandleEx(file.as_raw_handle() as _, FileBasicInfo, basic.as_mut_ptr().cast(), size) } != 0 {
        unsafe { basic.assume_init().ChangeTime }
    } else {
        0
    };
    let linked = info.nNumberOfLinks > 1 || info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT != 0;
    Some((format!("{}:{id}:{changed}", info.dwVolumeSerialNumber), linked))
}

fn look(folder: &Path, path: &Path) -> Option<Seen> {
    // Not followed: a link may lead out of the folder the owner picked.
    let meta = std::fs::symlink_metadata(path).ok().filter(|m| m.is_file())?;
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        use windows_sys::Win32::Storage::FileSystem::{FILE_FLAG_OPEN_REPARSE_POINT, FILE_READ_ATTRIBUTES};
        let file = std::fs::OpenOptions::new().access_mode(FILE_READ_ATTRIBUTES).custom_flags(FILE_FLAG_OPEN_REPARSE_POINT).open(path).ok()?;
        from_metadata(folder, path, &meta, &file)
    }
    #[cfg(not(windows))]
    from_metadata(folder, path, &meta)
}

fn from_metadata(folder: &Path, path: &Path, meta: &std::fs::Metadata, #[cfg(windows)] file: &std::fs::File) -> Option<Seen> {
    let since = meta.modified().ok()?.duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
    #[cfg(unix)]
    let (identity, linked) = {
        use std::os::unix::fs::MetadataExt;
        (format!("{}:{}:{}:{}", meta.dev(), meta.ino(), meta.ctime(), meta.ctime_nsec()), meta.nlink() > 1)
    };
    #[cfg(windows)]
    let (identity, linked) = windows_stamp(file)?;
    #[cfg(not(any(unix, windows)))]
    let (identity, linked) = (format!("{:?}", meta.created().ok()), false);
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
        stamp: format!("{}:{}:{}:{in_cloud}:{linked}:{identity}", extract::VERSION, meta.len(), since.as_nanos()),
        size: meta.len(),
        modified: since.as_secs() as i64,
        in_cloud,
        linked,
    })
}

fn open_current(folder: &Path, seen: &Seen) -> Option<std::fs::File> {
    if seen.in_cloud || seen.linked {
        return None;
    }
    let path = Path::new(&seen.path);
    let mut options = std::fs::File::options();
    options.read(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::OpenOptionsExt;
        options.custom_flags(windows_sys::Win32::Storage::FileSystem::FILE_FLAG_OPEN_REPARSE_POINT);
    }
    let file = options.open(path).ok()?;
    let meta = file.metadata().ok().filter(|m| m.is_file())?;
    #[cfg(windows)]
    let opened = from_metadata(folder, path, &meta, &file)?;
    #[cfg(not(windows))]
    let opened = from_metadata(folder, path, &meta)?;
    (opened.stamp == seen.stamp).then_some(file)
}

fn extension(path: &Path) -> String {
    path.extension().and_then(|e| e.to_str()).unwrap_or("").to_lowercase()
}

/// Read one file into the index, or note why not. The knowledge row beside it is what "Learn from
/// it" reads, so it follows the same rules.
fn read_blocks(cfg: &Config, folder: &str, seen: &Seen) -> std::result::Result<extract::Document, &'static str> {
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
    if seen.linked {
        return Err("It has another link or file name");
    }
    if seen.size > kind.max_bytes() {
        return Err(TOO_LARGE);
    }
    let file = open_current(Path::new(folder), seen).ok_or(NO_ACCESS)?;
    let mut bytes = Vec::new();
    let read = file.take(seen.size + 1).read_to_end(&mut bytes).map_err(|_| NO_ACCESS)?;
    if read as u64 != seen.size {
        return Err(NO_ACCESS);
    }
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
fn in_place(index: &Index, folder: &Path, path: &Path) -> bool {
    dunce::canonicalize(folder).is_ok_and(|real| index.is_target(folder, &real).unwrap_or(false) && under_root(&real, folder, path))
}

fn under_root(real: &Path, folder: &Path, path: &Path) -> bool {
    let Ok(rest) = path.strip_prefix(folder) else { return false };
    dunce::canonicalize(path).is_ok_and(|p| p == real.join(rest))
}

pub(super) fn current_document(cfg: &Config, index: &Index, folder: &str, path: &str) -> Option<String> {
    if !cfg.sources.folders.iter().any(|f| f == folder) {
        return None;
    }
    let (root, item) = (Path::new(folder), Path::new(path));
    if !in_place(index, root, item) || matches!(classify_path(item, root, cfg, false), Effect::Refused | Effect::SensitiveRead) {
        return None;
    }
    let seen = look(root, item)?;
    open_current(root, &seen)?;
    Some(seen.stamp)
}

pub(crate) fn folder_found(index: Option<&Index>, root: &Path) -> Result<bool> {
    Ok(match (index, dunce::canonicalize(root)) {
        (_, Err(_)) => false,
        (Some(i), Ok(real)) if !i.is_target(root, &real)? => false,
        _ => std::fs::read_dir(root).is_ok(),
    })
}

pub(crate) fn available(cfg: &Config, index: &Index, hit: &super::index::Hit) -> bool {
    current_document(cfg, index, &hit.folder, &hit.path).is_some_and(|stamp| index.matches_passage(hit, &stamp).unwrap_or(false))
}

pub fn check_citation(cfg: &Config, hit: &super::index::Hit) -> Citation {
    let Ok(Some(index)) = Index::existing(&cfg.home) else { return Citation::Unavailable };
    check_indexed_citation(cfg, &index, hit)
}

pub(crate) fn check_indexed_citation(cfg: &Config, index: &Index, hit: &super::index::Hit) -> Citation {
    let folder = Path::new(&hit.folder);
    let path = Path::new(&hit.path);
    if hit.text.is_empty() || !cfg.sources.folders.contains(&hit.folder) || !path.starts_with(folder) {
        return Citation::Unavailable;
    }
    if !dunce::canonicalize(folder).is_ok_and(|real| index.is_target(folder, &real).unwrap_or(false) && real.is_dir()) {
        return Citation::Unavailable;
    }
    if std::fs::symlink_metadata(path).is_err_and(|e| e.kind() == std::io::ErrorKind::NotFound) {
        return Citation::Missing;
    }
    let stable = || in_place(index, folder, path);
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

enum FileResult {
    Ready,
    LeftOut,
    Inaccessible,
}

fn save_summary(store: &Store, seen: &Seen, blocks: &[extract::Block]) -> Result<()> {
    let mut excerpt = String::new();
    for block in blocks {
        excerpt.push_str(&block.text);
        excerpt.push('\n');
        if excerpt.len() > 16_000 {
            break;
        }
    }
    let excerpt: String = excerpt.trim_end().chars().take(4_000).collect();
    store.upsert_knowledge(SOURCE, &seen.path, &seen.name, &excerpt, seen.modified)?;
    Ok(())
}

fn take(store: &Store, cfg: &Config, index: &mut Index, folder: &str, seen: &Seen) -> Result<FileResult> {
    match read_blocks(cfg, folder, seen) {
        Ok(blocks) => {
            let (root, path) = (Path::new(folder), Path::new(&seen.path));
            if !in_place(index, root, path) || look(root, path).is_none_or(|after| after.stamp != seen.stamp) {
                return Ok(FileResult::Inaccessible);
            }
            let pending = format!("pending:{}", seen.stamp);
            let (passages, in_part) = passages::cut_most(&blocks);
            index.put(folder, &seen.path, &seen.name, &pending, &passages, in_part)?;
            save_summary(store, seen, &blocks)?;
            index.confirm_summary(&seen.path, &pending, &seen.stamp)?;
            Ok(FileResult::Ready)
        }
        Err(why) => {
            // Without a stamp the file is looked at again by the next pass.
            let again = why == NO_ACCESS || why == extract::TOO_SLOW;
            let stamp = if again { "" } else { &seen.stamp };
            index.leave_out(folder, &seen.path, &seen.name, stamp, why)?;
            store.remove_knowledge(SOURCE, &seen.path)?;
            Ok(if why == NO_ACCESS { FileResult::Inaccessible } else { FileResult::LeftOut })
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
        let (root, item) = (Path::new(&folder), Path::new(path));
        if !cfg.sources.folders.contains(&folder) {
            index.drop_file(path)?;
            store.remove_knowledge(SOURCE, path)?;
            changed = true;
            continue;
        }
        let Ok(real) = dunce::canonicalize(root) else { continue };
        if !index.is_target(root, &real)? || !real.is_dir() {
            continue;
        }
        let allowed = !matches!(classify_path(item, root, cfg, false), Effect::Refused | Effect::SensitiveRead);
        let current = if allowed && under_root(&real, root, item) { look(root, item) } else { None };
        match current {
            Some(seen) if index.stamp(path)?.as_deref() == Some(seen.stamp.as_str()) => continue,
            Some(seen) => {
                take(store, cfg, index, &folder, &seen)?;
            }
            // Its disk may only be unplugged. The next pass finds out; this answer goes without it.
            None if allowed && item.symlink_metadata().is_err_and(|e| e.kind() != std::io::ErrorKind::NotFound) => continue,
            None => {
                index.drop_file(path)?;
                store.remove_knowledge(SOURCE, path)?;
            }
        }
        changed = true;
    }
    Ok(changed)
}

fn reconcile_summaries(store: &Store, cfg: &Config, index: &Index, folders: &dyn Fn() -> Vec<String>, away: &[String]) -> Result<()> {
    let mut after = String::new();
    loop {
        let summaries = store.knowledge_refs_after(SOURCE, &after)?;
        let files = index.ready_after(&after)?;
        let Some(last) = summaries.last().into_iter().chain(files.last()).min() else { return Ok(()) };
        after.clone_from(last);
        if files == summaries {
            continue;
        }
        let selected = folders();
        let missing: Vec<_> = summaries.iter().take_while(|path| *path <= &after)
            .filter(|path| files.binary_search(path).is_err())
            .filter(|path| !away.iter().any(|f| selected.contains(f) && Path::new(path).starts_with(f)))
            .cloned().collect();
        store.remove_knowledge_refs(SOURCE, &missing)?;
        for path in files.iter().take_while(|path| *path <= &after).filter(|path| summaries.binary_search(path).is_err()) {
            let Some((folder, _)) = index.place_of(path)? else { continue };
            if !selected.contains(&folder) || away.contains(&folder) {
                continue;
            }
            let Some(seen) = look(Path::new(&folder), Path::new(path)) else { continue };
            if index.matching_owner(path, &seen.stamp)?.as_ref() != Some(&folder) || !in_place(index, Path::new(&folder), Path::new(path)) {
                continue;
            }
            let Ok(blocks) = read_blocks(cfg, &folder, &seen) else { continue };
            if folders().contains(&folder) && current_document(cfg, index, &folder, path).as_ref() == Some(&seen.stamp) && index.is_ready(path)? {
                save_summary(store, &seen, &blocks)?;
            }
        }
    }
}

/// Make the index like the folders in the settings. `folders` is asked again as it goes, so one the
/// owner removes meanwhile is not read further. Returns how many files were read or read again.
pub fn run(store: &Store, cfg: &Config, folders: &dyn Fn() -> Vec<String>) -> Result<usize> {
    let state = state(&cfg.home);
    let _pass = state.pass.lock().unwrap_or_else(|e| e.into_inner());
    let selected = folders();
    if !selected.is_empty() {
        state.startup_checked.store(true, Ordering::Relaxed);
    }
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
    let mut checked = 0;
    let mut away: Vec<String> = vec![];
    for folder in &selected {
        // Unplugged, renamed or not allowed: what is known stays until it can be looked at again.
        let has_previous_files = index.begin_scan(folder)?;
        let root = Path::new(folder);
        let Some(identity) = scan_root(root) else {
            away.push(folder.clone());
            continue;
        };
        if !index.bind_folder(folder, &identity.real)? || std::fs::read_dir(root).is_err() {
            away.push(folder.clone());
            continue;
        }
        let mut complete = true;
        for (position, entry) in files_in(root, cfg).enumerate() {
            if position % 20 == 0 {
                set(checked, 0);
                if !folders().contains(folder) {
                    complete = false;
                    break;
                }
            }
            let Ok(entry) = entry else {
                complete = false;
                continue;
            };
            if entry.error().is_some() {
                complete = false;
            }
            if !entry.file_type().is_some_and(|t| t.is_file()) {
                continue;
            }
            let path = entry.path();
            let ext = extension(path);
            if Kind::of(&ext).is_none() && !Kind::is_unreadable(&ext) {
                continue;
            }
            checked += 1;
            let Some(seen) = look(root, path).filter(|_| under_root(&identity.real, root, path)) else {
                complete = false;
                continue;
            };
            // A folder inside another picked folder: the first one keeps its files.
            let unchanged = index.matching_owner(&seen.path, &seen.stamp)?.is_some_and(|owner| &owner == folder || selected.contains(&owner));
                // Files Heron must not read are judged on every pass, not only when they change.
            let newly_refused = unchanged && matches!(classify_path(path, root, cfg, false), Effect::Refused | Effect::SensitiveRead) && index.is_ready(&seen.path)?;
            if !unchanged || newly_refused {
                match take(store, cfg, &mut index, folder, &seen)? {
                    FileResult::Ready => read += 1,
                    FileResult::LeftOut => {}
                    FileResult::Inaccessible => complete = false,
                }
            }
            if has_previous_files {
                index.seen(&seen.path)?;
            }
        }
        set(checked, 0);
        if complete && folders().contains(folder) && scan_root(root).as_ref() == Some(&identity) && std::fs::read_dir(root).is_ok() {
            index.finish_scan(folder)?;
        } else {
            away.push(folder.clone());
        }
    }
    let now = folders();
    for folder in index.folders()?.into_iter().filter(|f| !now.contains(f)) {
        index.drop_folder(&folder)?;
    }
    // What "Learn from it" may read is what the index has, and nothing older.
    reconcile_summaries(store, cfg, &index, folders, &away)?;
    // A conversation deletes its own marks. This catches any that ended another way.
    for session in index.sessions_before(crate::util::now_ts() - 7 * 86_400)? {
        if store.session_origin(&session).is_none() {
            index.forget_session(&session)?;
        }
    }
    Ok(read)
}

/// The documents in a folder, and whether all of it could be seen. None: the folder cannot be opened.
#[derive(PartialEq)]
struct ScanRoot {
    real: PathBuf,
    #[cfg(unix)]
    identity: (u64, u64),
}

fn scan_root(folder: &Path) -> Option<ScanRoot> {
    let real = dunce::canonicalize(folder).ok()?;
    #[cfg(unix)]
    let identity = {
        use std::os::unix::fs::MetadataExt;
        let meta = std::fs::metadata(folder).ok()?;
        (meta.dev(), meta.ino())
    };
    Some(ScanRoot {
        real,
        #[cfg(unix)]
        identity,
    })
}

fn files_in(folder: &Path, cfg: &Config) -> ignore::Walk {
    let roots = ReadRoots::of(cfg);
    ignore::WalkBuilder::new(folder)
        .follow_links(false)
        .hidden(true)
        .filter_entry(move |e| {
            let is_dir = e.file_type().is_some_and(|t| t.is_dir());
            roots.refused(e.path()).is_none() && !(is_dir && e.depth() > 0 && (BUNDLES.contains(&extension(e.path()).as_str()) || e.file_name() == "node_modules"))
        })
        .build()
}

/// [`run`], off the async threads, with the app's settings as they are at each moment.
pub async fn run_for(app: &crate::app::App) -> Result<usize> {
    let live = app.config_reader();
    let store = app.store.clone();
    let cfg = app.cfg();
    tokio::task::spawn_blocking(move || run(&store, &cfg, &|| live().sources.folders.clone())).await?
}

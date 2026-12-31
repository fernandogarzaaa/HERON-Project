use crate::config::Config;
use crate::my_files::{
    extract::{self, Kind},
    secrets,
};
use crate::permissions::{classify_path, is_secret_path, Effect, ReadRoots};
use std::collections::HashMap;
use std::fs;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

#[derive(Default)]
struct Mounts(HashMap<PathBuf, bool>);

impl Mounts {
    fn snapshot() -> io::Result<Self> {
        #[cfg(target_os = "macos")]
        if !crate::test_isolation::isolation_enabled() {
            return Self::snapshot_mac();
        }
        Ok(Self::default())
    }

    #[cfg(target_os = "macos")]
    fn snapshot_mac() -> io::Result<Self> {
        use std::mem::{size_of, MaybeUninit};
        use std::os::unix::ffi::OsStringExt;
        let count = unsafe { libc::getfsstat(std::ptr::null_mut(), 0, libc::MNT_NOWAIT) };
        if count <= 0 {
            return Err(io::Error::last_os_error());
        }
        let capacity = count as usize + 16;
        let bytes = i32::try_from(capacity * size_of::<libc::statfs>()).map_err(io::Error::other)?;
        let mut rows = vec![MaybeUninit::<libc::statfs>::zeroed(); capacity];
        let n = unsafe { libc::getfsstat(rows.as_mut_ptr().cast(), bytes, libc::MNT_NOWAIT) };
        if n <= 0 || n as usize >= capacity {
            return Err(io::Error::other("Local drives changed during discovery"));
        }
        let mut mounts = Self::default();
        for row in rows.into_iter().take(n as usize) {
            let mount = unsafe { row.assume_init() };
            let bytes = mount.f_mntonname.iter().take_while(|&&c| c != 0).map(|&c| c as u8).collect();
            let path = PathBuf::from(std::ffi::OsString::from_vec(bytes));
            let local = mount.f_flags as i32 & libc::MNT_LOCAL != 0;
            mounts
                .0
                .entry(crate::permissions::data_volume_normalized(&path))
                .and_modify(|v| *v &= local)
                .or_insert(local);
        }
        if !mounts.0.contains_key(Path::new("/")) {
            return Err(io::Error::other("The Mac volume is unavailable"));
        }
        Ok(mounts)
    }

    fn local(&self, path: &Path) -> bool {
        !path.ancestors().any(|ancestor| self.0.get(ancestor) == Some(&false))
    }
}

#[derive(Default)]
pub(super) struct Roots {
    pub dirs: Vec<PathBuf>,
    pub unavailable: usize,
    mounts: Mounts,
}

impl Roots {
    pub fn allows(&self, root: &str, path: &str) -> bool {
        let (root, path) = (Path::new(root), Path::new(path));
        self.dirs.iter().any(|dir| dir == root)
            && descendant(root, path)
            && self.mounts.local(root)
            && !path.ancestors().take_while(|&p| p != root).any(|p| self.mounts.0.contains_key(p))
    }
}

pub(super) fn roots(cfg: &Config) -> Roots {
    if crate::test_isolation::isolation_enabled() {
        let mut roots = Roots::default();
        if crate::test_isolation::is_temporary(&cfg.home) && cfg.home.ends_with("home") {
            let path = cfg.home.with_file_name("test-mac");
            if fs::symlink_metadata(&path).is_ok_and(|m| m.is_dir()) {
                if let Ok(real) = dunce::canonicalize(&path) {
                    if crate::test_isolation::is_temporary(&real)
                        && real.parent() == dunce::canonicalize(&cfg.home).ok().as_deref().and_then(Path::parent)
                    {
                        roots.dirs.push(real);
                    }
                }
            }
        }
        return roots;
    }
    #[cfg(target_os = "macos")]
    {
        mac_roots(cfg)
    }
    #[cfg(not(target_os = "macos"))]
    Roots::default()
}

#[cfg(target_os = "macos")]
fn mac_roots(cfg: &Config) -> Roots {
    let Ok(mounts) = Mounts::snapshot() else {
        return Roots { unavailable: 1, ..Roots::default() };
    };
    discover_mac(cfg, mounts, dirs::home_dir(), Path::new("/"))
}

#[cfg(target_os = "macos")]
fn discover_mac(cfg: &Config, mounts: Mounts, home: Option<PathBuf>, disk: &Path) -> Roots {
    use std::os::unix::fs::MetadataExt;
    let mut result = Roots { mounts, ..Roots::default() };
    let mut candidates = Vec::new();
    if let Some(home) = home.as_ref() {
        if result.mounts.local(home) && fs::symlink_metadata(home).is_ok_and(|meta| meta.is_dir()) {
            'cloud: for suffix in ["Library/CloudStorage", "Library/Mobile Documents/com~apple~CloudDocs"] {
                let mut path = home.clone();
                for component in Path::new(suffix) {
                    path.push(component);
                    if !result.mounts.local(&path) {
                        continue 'cloud;
                    }
                    match fs::symlink_metadata(&path) {
                        Ok(meta) if meta.is_dir() && !cloud_only(&meta) => {}
                        Err(e) if e.kind() != io::ErrorKind::NotFound => {
                            result.unavailable += 1;
                            continue 'cloud;
                        }
                        _ => continue 'cloud,
                    }
                }
                candidates.push(path);
            }
        }
        candidates.push(home.clone());
    }
    candidates.push(disk.join("Users/Shared"));
    if let Ok(entries) = fs::read_dir(disk) {
        for item in entries {
            let Ok(entry) = item else {
                result.unavailable += 1;
                continue;
            };
            let name = entry.file_name();
            let Some(name) = name.to_str() else { continue };
            if name.starts_with('.')
                || matches!(
                    name,
                    "Applications"
                        | "Library"
                        | "Users"
                        | "Volumes"
                        | "Network"
                        | "dev"
                        | "cores"
                        | "private"
                        | "System"
                        | "bin"
                        | "sbin"
                        | "usr"
                        | "etc"
                        | "var"
                        | "tmp"
                        | "home"
                        | "opt"
                )
            {
                continue;
            }
            let path = entry.path();
            if result.mounts.local(&path) && entry.file_type().is_ok_and(|ft| ft.is_dir()) {
                candidates.push(path);
            }
        }
    } else {
        result.unavailable += 1;
    }
    let volumes = disk.join("Volumes");
    for (path, local) in &result.mounts.0 {
        if *local && path.parent() == Some(volumes.as_path()) {
            candidates.push(path.clone());
        }
    }
    let mut seen = std::collections::HashSet::new();
    for path in candidates {
        if !result.mounts.local(&path) || !root_name_allowed(&path, cfg) {
            continue;
        }
        let Ok(meta) = fs::symlink_metadata(&path) else {
            if home.as_ref() != Some(&path) {
                result.unavailable += 1;
            }
            continue;
        };
        if directory_ok(&path, &path, &meta) && seen.insert((meta.dev(), meta.ino())) {
            result.dirs.push(path);
        }
    }
    if !home.is_some_and(|path| result.dirs.contains(&path)) {
        result.unavailable += 1;
    }
    result
}

fn ext(path: &Path) -> String {
    path.extension().and_then(|s| s.to_str()).unwrap_or_default().to_ascii_lowercase()
}

fn kind(path: &Path) -> Option<Kind> {
    let ext = ext(path);
    if ext.is_empty()
        && path
            .file_name()
            .and_then(|name| name.to_str())
            .is_some_and(|n| matches!(n, "Makefile" | "Dockerfile" | "Rakefile"))
    {
        return Some(Kind::Text);
    }
    Kind::of(&ext).or(match ext.as_str() {
        "rs" | "swift" | "c" | "h" | "cpp" | "hpp" | "cc" | "m" | "mm" | "go" | "py" | "rb" | "java" | "kt" | "ts" | "tsx" | "js"
        | "mjs" | "jsx" | "css" | "vue" | "svelte" | "scala" | "cs" | "dart" | "php" | "sql" | "r" | "lua" | "sh" | "zsh" | "bash"
        | "graphql" | "gql" | "kts" | "cjs" | "cmake" | "proto" | "ex" | "exs" | "zig" | "mdx" => Some(Kind::Text),
        _ => None,
    })
}

fn descendant(root: &Path, path: &Path) -> bool {
    root.is_absolute()
        && path != root
        && path
            .strip_prefix(root)
            .is_ok_and(|tail| tail.components().all(|c| matches!(c, std::path::Component::Normal(_))))
}

fn allowed_name(path: &Path) -> bool {
    path.file_name().and_then(|n| n.to_str()).is_some_and(|name| {
        !name.starts_with('.')
            && !name.chars().any(char::is_control)
            && !secrets::in_name(name)
            && !secrets::in_text(name)
            && !is_secret_path(path)
            && !matches!(
                ext(path).as_str(),
                "cer" | "kdb" | "kdbx" | "ppk" | "keystore" | "keychain" | "keychain-db" | "mobileprovision"
            )
    })
}

fn root_name_allowed(root: &Path, cfg: &Config) -> bool {
    root.is_absolute()
        && root.parent().is_some()
        && allowed_name(root)
        && ReadRoots::of(cfg).refused(root).is_none()
        && matches!(classify_path(root, root, cfg, false), Effect::LocalRead)
}

fn ignored_directory(root: &Path, path: &Path, name: &str) -> bool {
    if path.parent() == Some(root)
        && (name.eq_ignore_ascii_case("Library")
            || root.parent() == Some(Path::new("/Volumes"))
                && matches!(name, "System" | "Users" | "private" | "Applications" | "Volumes" | "usr" | "dev"))
    {
        return true;
    }
    if matches!(
        name,
        "Keychains"
            | "Caches"
            | "Mail"
            | "Messages"
            | "Safari"
            | "Cookies"
            | "Containers"
            | "Group Containers"
            | "Accounts"
            | "Calendars"
            | "AddressBook"
            | "Application Support"
            | "Saved Application State"
            | "PersonalizationPortrait"
            | "Metadata"
            | "Biomes"
            | "Suggestions"
    ) && path
        .ancestors()
        .take_while(|p| p.starts_with(root))
        .any(|p| p.file_name().is_some_and(|n| n.eq_ignore_ascii_case("Library")))
    {
        return true;
    }
    matches!(
        name,
        "node_modules" | "__pycache__" | "Backups.backupdb" | "Keychains" | "MobileSync" | "CoreSimulator" | "DerivedData"
    ) || name == "target"
        && path
            .parent()
            .is_some_and(|p| fs::symlink_metadata(p.join("Cargo.toml")).is_ok_and(|m| m.is_file()))
        || matches!(
            ext(path).as_str(),
            "app"
                | "photoslibrary"
                | "musiclibrary"
                | "tvlibrary"
                | "bundle"
                | "framework"
                | "xcodeproj"
                | "xcworkspace"
                | "sparsebundle"
                | "backupdb"
                | "backup"
                | "xpc"
                | "plugin"
                | "appex"
                | "timemachine"
        )
}

#[cfg(target_os = "macos")]
fn hidden_or_dataless(meta: &fs::Metadata) -> bool {
    use std::os::macos::fs::MetadataExt;
    const UF_HIDDEN: u32 = 0x0000_8000;
    meta.st_flags() & UF_HIDDEN != 0 || meta.is_dir() && cloud_only(meta)
}

#[cfg(not(target_os = "macos"))]
fn hidden_or_dataless(_meta: &fs::Metadata) -> bool {
    false
}

fn cloud_only(meta: &fs::Metadata) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::os::macos::fs::MetadataExt;
        const SF_DATALESS: u32 = 0x4000_0000;
        meta.st_flags() & SF_DATALESS != 0
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = meta;
        false
    }
}

fn directory_ok(root: &Path, path: &Path, meta: &fs::Metadata) -> bool {
    meta.is_dir()
        && !hidden_or_dataless(meta)
        && path
            .file_name()
            .and_then(|s| s.to_str())
            .is_some_and(|name| !ignored_directory(root, path, name))
        && dunce::canonicalize(path).is_ok_and(|p| p == path)
}

fn eligible_metadata(root: &fs::Metadata, meta: &fs::Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        root.dev() == meta.dev() && (!meta.is_file() || meta.nlink() == 1)
    }
    #[cfg(not(unix))]
    {
        let _ = (root, meta);
        true
    }
}

type Visit = io::Result<Option<Entry>>;

pub(super) fn walk<'a>(root: &'a Path, cfg: &'a Config) -> Box<dyn Iterator<Item = Visit> + 'a> {
    let mounts = match Mounts::snapshot() {
        Ok(mounts) => mounts,
        Err(e) => return Box::new(std::iter::once(Err(e))),
    };
    if !mounts.local(root) || !root_name_allowed(root, cfg) {
        return Box::new(std::iter::once(Ok(None)));
    }
    let root_meta = match fs::symlink_metadata(root) {
        Ok(meta) if directory_ok(root, root, &meta) => meta,
        Ok(_) => return Box::new(std::iter::once(Ok(None))),
        Err(e) => return Box::new(std::iter::once(Err(e))),
    };
    let mut stack = match fs::read_dir(root) {
        Ok(dir) => vec![dir],
        Err(e) => return Box::new(std::iter::once(Err(e))),
    };
    let denied = ReadRoots::of(cfg);
    let separate_home = (!crate::test_isolation::isolation_enabled()).then(dirs::home_dir).flatten();
    Box::new(std::iter::from_fn(move || loop {
        let dir = stack.last_mut()?;
        let Some(item) = dir.next() else {
            stack.pop();
            continue;
        };
        return Some(item.and_then(|item| {
            let path = item.path();
            if mounts.0.contains_key(&path)
                || separate_home.as_ref() == Some(&path)
                || denied.refused(&path).is_some()
                || !allowed_name(&path)
            {
                return Ok(None);
            }
            // Windows lists a size and a time in the folder that can lag behind the file itself.
            let meta = fs::symlink_metadata(&path)?;
            let Some(entry) = Entry::inspect(root, &path, cfg, &root_meta, &meta) else {
                return Ok(None);
            };
            if entry.mode == Mode::Folder {
                stack.push(fs::read_dir(&path)?);
            }
            Ok(Some(entry))
        }));
    }))
}

#[derive(Clone, Copy, PartialEq)]
#[repr(i64)]
pub(super) enum Mode {
    Folder = 0,
    Name = 1,
    Content = 2,
    Cloud = 3,
    Failed = 4,
    Omit = 5,
    NoText = 6,
}

pub(super) struct Entry {
    pub root: String,
    pub path: String,
    pub name: String,
    pub stamp: String,
    pub modified: i64,
    pub mode: Mode,
    pub bytes: u64,
}

fn stamp(meta: &fs::Metadata) -> (String, i64, bool) {
    let since = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .unwrap_or_default();
    let cloud = cloud_only(meta);
    #[cfg(unix)]
    let ident = {
        use std::os::unix::fs::MetadataExt;
        format!(
            "{}:{}:{}:{}:{}",
            meta.dev(),
            meta.ino(),
            meta.nlink(),
            meta.ctime(),
            meta.ctime_nsec()
        )
    };
    #[cfg(not(unix))]
    let ident = "";
    if meta.is_dir() {
        // A folder is found by its name and place, which stay the same when something in it changes.
        return ("folder".into(), since.as_secs() as i64, cloud);
    }
    (
        format!("{}:{ident}:{}:{}:{cloud}", extract::VERSION, meta.len(), since.as_nanos()),
        since.as_secs() as i64,
        cloud,
    )
}

impl Entry {
    fn inspect(root: &Path, path: &Path, cfg: &Config, root_meta: &fs::Metadata, meta: &fs::Metadata) -> Option<Self> {
        if !eligible_metadata(root_meta, meta)
            || hidden_or_dataless(meta)
            || !(meta.is_file() || directory_ok(root, path, meta))
            || !matches!(classify_path(path, root, cfg, false), Effect::LocalRead)
        {
            return None;
        }
        let (stamp, modified, cloud) = stamp(meta);
        let mode = if meta.is_dir() {
            Mode::Folder
        } else if cloud {
            Mode::Cloud
        } else if kind(path).is_some_and(|kind| meta.len() <= kind.max_bytes()) {
            Mode::Content
        } else {
            Mode::Name
        };
        Some(Self {
            root: root.to_str()?.into(),
            path: path.to_str()?.into(),
            name: path.file_name()?.to_str()?.into(),
            stamp,
            modified,
            bytes: meta.len(),
            mode,
        })
    }

    pub fn current(root: &str, path: &str, expected: &str, cfg: &Config) -> Option<Self> {
        let (root, path) = (Path::new(root), Path::new(path));
        if !descendant(root, path) || !root_name_allowed(root, cfg) || !allowed_name(path) {
            return None;
        }
        let root_meta = fs::symlink_metadata(root).ok()?;
        if !directory_ok(root, root, &root_meta) {
            return None;
        }
        let mut parent = root.to_path_buf();
        for part in path.parent()?.strip_prefix(root).ok()?.components() {
            parent.push(part);
            if !allowed_name(&parent) {
                return None;
            }
            let meta = fs::symlink_metadata(&parent).ok()?;
            if !eligible_metadata(&root_meta, &meta) || !directory_ok(root, &parent, &meta) {
                return None;
            }
        }
        let meta = fs::symlink_metadata(path).ok()?;
        let entry = Self::inspect(root, path, cfg, &root_meta, &meta)?;
        if entry.stamp != expected || dunce::canonicalize(path).ok()? != path {
            return None;
        }
        if entry.mode == Mode::Content {
            entry.open().ok()?;
        }
        Some(entry)
    }

    pub fn plain_text(&self) -> bool {
        self.mode == Mode::Content && kind(Path::new(&self.path)).is_some_and(Kind::is_plain)
    }

    fn unchanged(&self, meta: &fs::Metadata) -> bool {
        meta.is_file() && !cloud_only(meta) && !hidden_or_dataless(meta) && stamp(meta).0 == self.stamp
    }

    fn open(&self) -> Result<fs::File, Mode> {
        let path = Path::new(&self.path);
        if dunce::canonicalize(path).ok().as_deref() != Some(path)
            || !self.unchanged(&fs::symlink_metadata(path).map_err(|_| Mode::Failed)?)
        {
            return Err(Mode::Omit);
        }
        let mut options = fs::OpenOptions::new();
        options.read(true);
        #[cfg(unix)]
        {
            use std::os::unix::fs::OpenOptionsExt;
            options.custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK);
        }
        let file = options.open(path).map_err(|_| Mode::Failed)?;
        if !self.unchanged(&file.metadata().map_err(|_| Mode::Failed)?) {
            return Err(Mode::Omit);
        }
        Ok(file)
    }

    pub fn read(&self) -> Result<String, Mode> {
        if self.mode != Mode::Content {
            return Ok(String::new());
        }
        let path = Path::new(&self.path);
        let Some(kind) = kind(path) else { return Err(Mode::Omit) };
        if self.bytes > kind.max_bytes() {
            return Err(Mode::Omit);
        }
        let mut bytes = Vec::with_capacity(self.bytes as usize);
        self.open()?
            .take(self.bytes + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| Mode::Failed)?;
        if bytes.len() as u64 != self.bytes {
            return Err(Mode::Omit);
        }
        let blocks = extract::read_apart(kind, &ext(path), bytes).map_err(|reason| match reason {
            extract::Unread::NoText => Mode::NoText,
            extract::Unread::Damaged | extract::Unread::Locked | extract::Unread::TooSlow => Mode::Failed,
        })?;
        let body = blocks.blocks.into_iter().map(|b| b.text).collect::<Vec<_>>().join("\n");
        if secrets::in_text(&body)
            || dunce::canonicalize(path).ok().as_deref() != Some(path)
            || !fs::symlink_metadata(path).is_ok_and(|m| self.unchanged(&m))
        {
            return Err(Mode::Omit);
        }
        Ok(body)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn fixture() -> (tempfile::TempDir, Config, PathBuf) {
        assert!(crate::test_isolation::isolation_enabled());
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config {
            home: dir.path().join("home"),
            ..Config::default()
        };
        fs::create_dir(&cfg.home).unwrap();
        fs::create_dir(dir.path().join("test-mac")).unwrap();
        let root = roots(&cfg).dirs.pop().unwrap();
        (dir, cfg, root)
    }

    fn cached(root: &Path, path: &Path, cfg: &Config) -> Option<Entry> {
        let stamp = stamp(&fs::symlink_metadata(path).unwrap()).0;
        Entry::current(root.to_str().unwrap(), path.to_str().unwrap(), &stamp, cfg)
    }

    #[test]
    fn mac_library_revalidates_ancestor_exclusions_before_returning_cached_hits() {
        let (_dir, cfg, root) = fixture();
        for folder in [
            "Project",
            "Project/Library",
            "Project/Library/Accounts",
            ".private",
            "Passwords",
            "API keys",
            "Data.app",
            "Library/Containers",
            "Library/Mail",
            "Library/Cookies",
            "Library/CloudStorage/.cache",
            "Library/Keychains",
            "Library/Application Support",
        ] {
            let parent = root.join(folder);
            fs::create_dir_all(&parent).unwrap();
            let path = parent.join("report.txt");
            fs::write(&path, "Freight").unwrap();
            assert_eq!(
                cached(&root, &path, &cfg).is_some(),
                matches!(folder, "Project" | "Project/Library"),
                "{folder}"
            );
        }
    }

    #[cfg(unix)]
    #[test]
    fn mac_library_does_not_index_a_second_name_for_protected_data() {
        let (_dir, cfg, root) = fixture();
        let path = root.join("project.txt");
        fs::write(&path, "Forecast").unwrap();
        let entry = cached(&root, &path, &cfg).unwrap();
        assert_eq!(entry.read().ok().as_deref(), Some("Forecast"));
        fs::hard_link(&path, cfg.home.join("copy.txt")).unwrap();
        assert!(cached(&root, &path, &cfg).is_none());
        assert!(entry.read().is_err());
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn mac_library_reports_an_unavailable_home_even_when_shared_files_are_readable() {
        let (_dir, cfg, disk) = fixture();
        let shared = disk.join("Users/Shared");
        let home = disk.join("Users/Owner");
        let alias = disk.join("Users/Linked");
        let network = disk.join("Users/Remote");
        for dir in [&shared, &home, &network] {
            fs::create_dir_all(dir).unwrap();
        }
        std::os::unix::fs::symlink(&home, &alias).unwrap();
        let discover = |owner| {
            let mounts = Mounts(HashMap::from([(network.clone(), false)]));
            discover_mac(&cfg, mounts, owner, &disk)
        };
        let ready = discover(Some(home.clone()));
        assert_eq!(ready.unavailable, 0);
        assert!(ready.dirs.contains(&home) && ready.dirs.contains(&shared));
        for owner in [None, Some(alias), Some(network.clone()), Some(disk.join("Users/Missing"))] {
            let partial = discover(owner.clone());
            assert_eq!(partial.dirs.as_slice(), std::slice::from_ref(&shared));
            assert_eq!(partial.unavailable, 1, "{owner:?}");
        }
    }

    #[test]
    fn mac_library_indexes_synced_project_folders_without_including_nested_private_stores() {
        let (_dir, cfg, home) = fixture();
        for suffix in ["Library/CloudStorage", "Library/Mobile Documents/com~apple~CloudDocs"] {
            let root = home.join(suffix);
            let invoice = root.join("Work/Accounts/Invoice.txt");
            let private = root.join("Work/Library/Accounts/Data.txt");
            for file in [&invoice, &private] {
                fs::create_dir_all(file.parent().unwrap()).unwrap();
                fs::write(file, "Receipt").unwrap();
            }
            let files: Vec<_> = walk(&root, &cfg)
                .filter_map(|entry| entry.unwrap())
                .filter(|entry| entry.mode == Mode::Content)
                .map(|entry| entry.name)
                .collect();
            assert_eq!(files, ["Invoice.txt"], "{suffix}");
            assert!(cached(&root, &invoice, &cfg).is_some());
            assert!(cached(&root, &private, &cfg).is_none());
        }
    }

    #[test]
    fn mac_library_admits_only_the_active_local_root_for_a_cached_path() {
        let (_dir, cfg, root) = fixture();
        let mut roots = roots(&cfg);
        let here = root.to_str().unwrap();
        let child = root.join("projects").join("Budget.md");
        let child = child.to_str().unwrap();
        assert!(roots.allows(here, child));
        assert!(!roots.allows(here, cfg.home.to_str().unwrap()));
        assert!(!roots.allows(here, root.join("../home/copy").to_str().unwrap()));
        assert!(!roots.allows(cfg.home.to_str().unwrap(), child));
        roots.mounts.0.insert(root.join("projects"), false);
        assert!(!roots.allows(here, child));
        roots.mounts.0.insert(root.join("projects"), true);
        assert!(!roots.allows(here, child));
        roots.dirs.push(root.join("projects"));
        assert!(roots.allows(root.join("projects").to_str().unwrap(), child));
        roots.mounts.0.insert(root.clone(), false);
        assert!(!roots.allows(root.join("projects").to_str().unwrap(), child));
    }

    #[test]
    fn mac_library_stops_before_private_trees_and_before_its_own_index() {
        let (_dir, mut cfg, root) = fixture();
        cfg.home = root.join("Application Data");
        let folders = [
            "Application Data",
            "Investments.app",
            ".hidden",
            "Draft CVV 123",
            "Library/Messages",
            "node_modules",
        ];
        for folder in folders {
            let dir = root.join(folder);
            fs::create_dir_all(&dir).unwrap();
            fs::write(dir.join("aside.md"), "off limits").unwrap();
        }
        fs::write(root.join("work.rs"), "fn compute() {}").unwrap();
        let mut omitted = 0;
        let mut found = vec![];
        for item in walk(&root, &cfg) {
            match item.unwrap() {
                None => omitted += 1,
                Some(entry) => found.push(entry.name),
            }
        }
        assert_eq!(found, ["work.rs"]);
        assert_eq!(omitted, folders.len());
        assert!(walk(&cfg.home, &cfg).all(|item| item.unwrap().is_none()));
    }

    #[test]
    fn mac_library_uses_only_eligible_plain_files_for_previews() {
        let (_dir, cfg, root) = fixture();
        for (name, plain) in [
            ("routes.swift", true),
            ("next.md", true),
            ("table.csv", true),
            ("Makefile", true),
            ("client.graphql", true),
            ("slides.pptx", false),
            ("photo.png", false),
        ] {
            let path = root.join(name);
            fs::write(&path, "Plan").unwrap();
            let entry = cached(&root, &path, &cfg).unwrap();
            assert_eq!(entry.bytes, 4);
            assert_eq!(entry.plain_text(), plain, "{name}");
        }
    }

    #[cfg(unix)]
    #[test]
    fn mac_library_revokes_results_if_a_parent_changes_to_a_link() {
        let (dir, cfg, root) = fixture();
        let parent = root.join("Work");
        let moved = dir.path().join("Other");
        fs::create_dir(&parent).unwrap();
        let path = parent.join("note.md");
        fs::write(&path, "Agenda").unwrap();
        let entry = cached(&root, &path, &cfg).unwrap();
        fs::rename(&parent, &moved).unwrap();
        std::os::unix::fs::symlink(&moved, &parent).unwrap();
        assert!(cached(&root, &path, &cfg).is_none());
        assert!(entry.read().is_err());
        assert!(walk(&root, &cfg).all(|item| item.unwrap().is_none()));
    }
}

//! Skills are local Markdown instructions in `~/.heron/skills/`.
//! A manifest is descriptive, not a permission grant: agent tool calls still
//! pass through HERON's permissions and approvals.
//!
//! Skills may be copied from untrusted registries. Do not follow symlinks out
//! of the skills directory or load unbounded data into the agent context.

use sha2::{Digest, Sha256};
use std::io::Read;
use std::path::Path;

const MAX_SKILLS: usize = 128;
// Bound directory enumeration as well as the number and size of loaded skills.
// Allow unrelated files, but fail closed rather than materializing an unbounded listing.
pub const MAX_SKILL_ENTRIES: usize = MAX_SKILLS * 8;
pub const MAX_SKILL_BYTES: u64 = 64 * 1024;

/// Reject a save before modifying any existing skill if the loader would
/// refuse the resulting file.
pub fn validate_skill_size(text: &str) -> anyhow::Result<()> {
    anyhow::ensure!(text.len() as u64 <= MAX_SKILL_BYTES,
        "skill is too large (max {} bytes)", MAX_SKILL_BYTES);
    Ok(())
}
const MAX_NAME_BYTES: usize = 80;

#[derive(Debug, Clone, PartialEq)]
pub struct Skill {
    pub name: String,
    pub description: String,
    pub body: String,
    /// Optional author-declared version; never trusted as a security proof.
    pub version: Option<String>,
    /// Optional author-declared provenance string; never fetched automatically.
    pub source: Option<String>,
    /// Suggested tools only, NOT automatically granted permissions.
    pub declared_tools: Vec<String>,
    /// Hash of the exact raw skill file, for reviewing changes before use.
    pub sha256: String,
}

fn summary(text: &str) -> String {
    text.trim()
        .trim_start_matches('#')
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .take(140)
        .collect()
}

fn metadata(value: &str, max: usize) -> Option<String> {
    let cleaned = value.trim().trim_matches(['"', '\'']);
    if cleaned.is_empty() || cleaned.chars().any(char::is_control) {
        return None;
    }
    // Truncate by Unicode scalar count; do not silently lose otherwise
    // useful skill descriptions because of long UTF-8 byte sequences.
    Some(cleaned.chars().take(max).collect())
}

fn parse(name: &str, text: &str) -> Skill {
    let mut description = None;
    let mut version = None;
    let mut source = None;
    let mut declared_tools = Vec::new();
    // Windows-authored files may have CRLF front matter; parsing normalizes
    // delimiters without changing the SHA-256 of the original source.
    let normalized = text.replace("\r\n", "\n");
    let mut body = normalized.as_str();
    if let Some(rest) = normalized.strip_prefix("---\n") {
        if let Some((front, after)) = rest.split_once("\n---") {
            for line in front.lines() {
                if let Some((key, raw)) = line.split_once(':') {
                    match key.trim() {
                        "description" => description = metadata(raw, 140),
                        "version" => version = metadata(raw, 48),
                        "source" => source = metadata(raw, 2048),
                        "tools" => {
                            // Metadata is not executable. Never feed tool
                            // declarations into HERON's standing grant list.
                            declared_tools = raw.split(',')
                                .filter_map(|s| metadata(s, 80))
                                .take(32)
                                .collect();
                        }
                        _ => {}
                    }
                }
            }
            body = after.trim_start_matches(['\r', '\n']);
        }
    }
    let description = description.unwrap_or_else(|| {
        summary(body.lines().find(|line| !line.trim().is_empty()).unwrap_or(""))
    });
    let sha256 = Sha256::digest(text.as_bytes())
        .iter()
        .map(|b| format!("{b:02x}"))
        .collect();
    Skill {
        name: name.to_string(),
        description,
        body: body.to_string(),
        version,
        source,
        declared_tools,
        sha256,
    }
}

fn valid_name(name: &str) -> bool {
    !name.is_empty()
        && name.len() <= MAX_NAME_BYTES
        && name != "."
        && name != ".."
        && !name.chars().any(char::is_control)
        && !name.chars().any(|c| c == '/' || c == '\\')
}

/// Whether `name` is a skill file name this loader would accept.
pub fn name_ok(name: &str) -> bool {
    valid_name(name)
}

fn within_skills_directory(root: &Path, path: &Path) -> bool {
    std::fs::canonicalize(path)
        .map(|resolved| resolved.starts_with(root))
        .unwrap_or(false)
}

#[cfg(unix)]
fn secure_open(root: &Path, expected_root: &std::fs::Metadata, folder: Option<&std::ffi::OsStr>, filename: &std::ffi::OsStr) -> std::io::Result<std::fs::File> {
    use std::ffi::CString;
    use std::os::fd::{AsRawFd, FromRawFd};
    use std::os::unix::ffi::OsStrExt;
    use std::os::unix::fs::MetadataExt;

    let croot = CString::new(root.as_os_str().as_bytes())
        .map_err(|_| std::io::Error::from(std::io::ErrorKind::InvalidInput))?;
    let cfile = CString::new(filename.as_bytes())
        .map_err(|_| std::io::Error::from(std::io::ErrorKind::InvalidInput))?;
    // SAFETY: CString pointers remain valid for the duration of each call;
    // returned owned File closes its descriptor on every path.
    let root_fd = unsafe {
        libc::open(croot.as_ptr(), libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
    };
    if root_fd < 0 { return Err(std::io::Error::last_os_error()); }
    let root_file = unsafe { std::fs::File::from_raw_fd(root_fd) };
    // A real directory can be renamed and replaced after enumeration without
    // becoming a symlink. Verify that this handle is the exact root we checked.
    let opened_root = root_file.metadata()?;
    if opened_root.dev() != expected_root.dev() || opened_root.ino() != expected_root.ino() {
        return Err(std::io::Error::new(
            std::io::ErrorKind::InvalidInput,
            "skills directory changed while loading",
        ));
    }

    let nested = if let Some(folder) = folder {
        let cname = CString::new(folder.as_bytes())
            .map_err(|_| std::io::Error::from(std::io::ErrorKind::InvalidInput))?;
        let fd = unsafe {
            libc::openat(root_file.as_raw_fd(), cname.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC)
        };
        if fd < 0 { return Err(std::io::Error::last_os_error()); }
        Some(unsafe { std::fs::File::from_raw_fd(fd) })
    } else {
        None
    };
    let parent = nested.as_ref().unwrap_or(&root_file);
    let fd = unsafe {
        libc::openat(parent.as_raw_fd(), cfile.as_ptr(),
            libc::O_RDONLY | libc::O_NOFOLLOW | libc::O_CLOEXEC | libc::O_NONBLOCK)
    };
    if fd < 0 { return Err(std::io::Error::last_os_error()); }
    Ok(unsafe { std::fs::File::from_raw_fd(fd) })
}

#[cfg(windows)]
fn secure_open(
    _root: &Path,
    _expected_root: &std::fs::Metadata,
    _folder: Option<&std::ffi::OsStr>,
    _filename: &std::ffi::OsStr,
) -> std::io::Result<std::fs::File> {
    // Path-based CreateFile resolution cannot pin every parent component.
    // Do not load untrusted skills until a RootDirectory-handle implementation
    // can reject reparse points throughout the path and verify final containment.
    Err(std::io::Error::new(
        std::io::ErrorKind::Unsupported,
        "Windows skill loading is disabled until reparse-safe handle-relative opens are available",
    ))
}

#[cfg(not(any(unix, windows)))]
fn secure_open(root: &Path, _expected_root: &std::fs::Metadata, folder: Option<&std::ffi::OsStr>, filename: &std::ffi::OsStr) -> std::io::Result<std::fs::File> {
    let path = match folder {
        Some(dir) => root.join(dir).join(filename),
        None => root.join(filename),
    };
    std::fs::File::open(path)
}

/// Collect at most MAX_SKILL_ENTRIES directory results. Iterator errors fail
/// closed; skipping them could otherwise make a stream of failed reads unbounded.
fn collect_bounded_entries(
    entries: impl Iterator<Item = std::io::Result<std::fs::DirEntry>>,
) -> Option<Vec<std::fs::DirEntry>> {
    let mut bounded_entries = Vec::with_capacity(MAX_SKILL_ENTRIES);
    for entry in entries.take(MAX_SKILL_ENTRIES + 1) {
        let entry = entry.ok()?;
        if bounded_entries.len() == MAX_SKILL_ENTRIES {
            return None;
        }
        bounded_entries.push(entry);
    }
    Some(bounded_entries)
}

/// Hold a home-scoped lock while checking and changing the bounded skills inventory.
/// The lock lives beside (not inside) the skills directory, so it is not counted as a skill entry.
pub(crate) fn lock_skill_writes(home: &Path) -> anyhow::Result<crate::config::ConfigLock> {
    lock_skill_writes_with_wait(home, crate::config::CONFIG_LOCK_WAIT)
}

fn lock_skill_writes_with_wait(
    home: &Path,
    wait: std::time::Duration,
) -> anyhow::Result<crate::config::ConfigLock> {
    crate::test_isolation::refuse_real_data_dir(home);
    std::fs::create_dir_all(home)?;
    // Config::load preserves HERON_HOME as supplied by the environment. Two
    // processes may therefore name the same directory through a symlink or
    // relative path; canonicalize before deriving the shared lock identity.
    let canonical_home = std::fs::canonicalize(home)?;
    let path = canonical_home.join("skills.lock");
    let mut options = std::fs::OpenOptions::new();
    options.create(true).truncate(false).read(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let file = options.open(&path)?;
    if !crate::config::lock_within(&file, wait)? {
        return Err(crate::config::lock_timed_out(wait));
    }
    Ok(crate::config::ConfigLock::held(file))
}

fn is_link_or_reparse(metadata: &std::fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        metadata.file_type().is_symlink() || metadata.file_attributes() & 0x400 != 0
    }
    #[cfg(not(windows))]
    {
        metadata.file_type().is_symlink()
    }
}

/// Hard links keep an in-root pathname while aliasing the same inode/file
/// outside the skills directory. Query link count from the opened handle;
/// canonical-path checks cannot distinguish hard links.
fn has_multiple_links(file: &std::fs::File) -> std::io::Result<bool> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        Ok(file.metadata()?.nlink() > 1)
    }
    #[cfg(windows)]
    {
        use std::os::windows::io::AsRawHandle;
        use windows_sys::Win32::Storage::FileSystem::{
            GetFileInformationByHandle, BY_HANDLE_FILE_INFORMATION,
        };
        let mut information = std::mem::MaybeUninit::<BY_HANDLE_FILE_INFORMATION>::zeroed();
        let succeeded = unsafe {
            GetFileInformationByHandle(file.as_raw_handle() as _, information.as_mut_ptr())
        };
        if succeeded == 0 {
            return Err(std::io::Error::last_os_error());
        }
        let information = unsafe { information.assume_init() };
        Ok(information.nNumberOfLinks > 1)
    }
    #[cfg(not(any(unix, windows)))]
    {
        let _ = file;
        Ok(false)
    }
}

/// Return metadata for a real skills directory. A symlink/junction is not a
/// trusted root, even if its target happens to be a directory.
pub(crate) fn validate_skills_root(dir: &Path) -> anyhow::Result<std::fs::Metadata> {
    let metadata = std::fs::symlink_metadata(dir)?;
    anyhow::ensure!(
        metadata.is_dir() && !is_link_or_reparse(&metadata),
        "skills directory must be a real directory, not a symlink or reparse point"
    );
    Ok(metadata)
}

/// Write a skill relative to the validated directory: whole, or not at all. Unix pins the expected
/// root identity and uses openat/O_NOFOLLOW so replacing the directory after enumeration cannot
/// redirect a save into a different directory. The text goes to a new file beside the old one and
/// takes its place once it is on the disk, so a full disk leaves the old skill as it was.
pub(crate) fn put_skill_file(
    dir: &Path,
    filename: &std::ffi::OsStr,
    expected_root: &std::fs::Metadata,
    body: &[u8],
) -> std::io::Result<()> {
    #[cfg(unix)]
    {
        use std::ffi::CString;
        use std::io::Write as _;
        use std::os::fd::{AsRawFd, FromRawFd};
        use std::os::unix::ffi::OsStrExt;
        use std::os::unix::fs::{MetadataExt, PermissionsExt};

        let invalid = |_| std::io::Error::from(std::io::ErrorKind::InvalidInput);
        let cdir = CString::new(dir.as_os_str().as_bytes()).map_err(invalid)?;
        let cfilename = CString::new(filename.as_bytes()).map_err(invalid)?;
        let temporary = CString::new(format!(".saving-{}", uuid::Uuid::new_v4().simple())).map_err(invalid)?;
        let root_fd = unsafe {
            libc::open(
                cdir.as_ptr(),
                libc::O_RDONLY | libc::O_DIRECTORY | libc::O_NOFOLLOW | libc::O_CLOEXEC,
            )
        };
        if root_fd < 0 {
            return Err(std::io::Error::last_os_error());
        }
        let root_file = unsafe { std::fs::File::from_raw_fd(root_fd) };
        let opened_root = root_file.metadata()?;
        if opened_root.dev() != expected_root.dev() || opened_root.ino() != expected_root.ino() {
            return Err(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "skills directory changed while saving",
            ));
        }
        let open = |name: &CString, flags: libc::c_int| {
            let fd = unsafe {
                libc::openat(
                    root_file.as_raw_fd(),
                    name.as_ptr(),
                    flags | libc::O_NOFOLLOW | libc::O_CLOEXEC,
                    0o600 as libc::c_uint,
                )
            };
            if fd < 0 { Err(std::io::Error::last_os_error()) } else { Ok(unsafe { std::fs::File::from_raw_fd(fd) }) }
        };

        // The file that is replaced has to be a regular one. O_NONBLOCK prevents a malicious FIFO
        // from hanging the save.
        let mode = match open(&cfilename, libc::O_WRONLY | libc::O_NONBLOCK) {
            Ok(old) => {
                let metadata = old.metadata()?;
                if !metadata.is_file() || has_multiple_links(&old)? {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::InvalidInput,
                        "skill target must be a regular file without external hard links",
                    ));
                }
                Some(metadata.permissions().mode() & 0o777)
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => None,
            Err(error) => return Err(error),
        };
        let saved = open(&temporary, libc::O_WRONLY | libc::O_CREAT | libc::O_EXCL).and_then(|mut file| {
            file.write_all(body)?;
            if let Some(mode) = mode {
                file.set_permissions(std::fs::Permissions::from_mode(mode))?;
            }
            file.sync_all()?;
            let renamed = unsafe { libc::renameat(root_file.as_raw_fd(), temporary.as_ptr(), root_file.as_raw_fd(), cfilename.as_ptr()) };
            if renamed != 0 { Err(std::io::Error::last_os_error()) } else { Ok(()) }
        });
        if saved.is_err() {
            unsafe { libc::unlinkat(root_file.as_raw_fd(), temporary.as_ptr(), 0) };
            return saved;
        }
        // The new name reaches the disk with the directory. The text is there already.
        let _ = root_file.sync_all();
        Ok(())
    }
    #[cfg(not(unix))]
    {
        let _ = (dir, filename, expected_root, body);
        Err(std::io::Error::new(
            std::io::ErrorKind::Unsupported,
            "Windows skill writes are disabled until reparse-safe handle-relative opens are available",
        ))
    }
}

/// Ensure a save will not make the directory exceed the loader's entry cap.
/// Existing files may be updated at capacity; a new name must reserve a slot.
/// Resolve the target through the filesystem so case-insensitive filesystems
/// recognize an existing differently-cased name without folding names globally.
pub(crate) fn validate_entry_capacity(
    dir: &Path,
    filename: &std::ffi::OsStr,
) -> anyhow::Result<bool> {
    let target_exists = match std::fs::symlink_metadata(dir.join(filename)) {
        Ok(_) => true,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => false,
        Err(error) => return Err(error.into()),
    };
    let entries = std::fs::read_dir(dir)?;
    let mut count = 0usize;
    for entry in entries.take(MAX_SKILL_ENTRIES + 1) {
        let _entry = entry?;
        count += 1;
        anyhow::ensure!(
            count <= MAX_SKILL_ENTRIES,
            "skills directory exceeds the maximum of {} entries",
            MAX_SKILL_ENTRIES
        );
    }
    if !target_exists && count >= MAX_SKILL_ENTRIES {
        anyhow::bail!(
            "skills directory is full (maximum {} entries); remove an unused file before adding another skill",
            MAX_SKILL_ENTRIES
        );
    }
    // Heron reads no more than this many, so one more would hide itself or another one.
    if !target_exists && load_all(dir).len() >= MAX_SKILLS {
        anyhow::bail!("there are {MAX_SKILLS} skills already, which is the most Heron reads. Remove one before adding another");
    }
    Ok(target_exists)
}

/// Read skills deterministically, imposing a limit on each file and the
/// number of skills. Direct symlinks and nested SKILL.md symlinks are ignored.
/// This deliberately does NOT install skills from URLs or trust their content.
pub fn load_all(dir: &Path) -> Vec<Skill> {
    // The skills root itself must not be a symlink. Canonicalizing it first
    // would redefine an outside target as the trusted root and admit every
    // file beneath it. On Unix, secure_open also opens this original path
    // with O_NOFOLLOW to close a replacement race after this metadata check.
    let Ok(root_metadata) = std::fs::symlink_metadata(dir) else {
        return vec![];
    };
    if is_link_or_reparse(&root_metadata) || !root_metadata.is_dir() {
        return vec![];
    }
    let Ok(root) = std::fs::canonicalize(dir) else {
        return vec![];
    };
    let Ok(entries) = std::fs::read_dir(dir) else {
        return vec![];
    };
    let Some(mut bounded_entries) = collect_bounded_entries(entries) else {
        return vec![];
    };
    bounded_entries.sort_by_key(|entry| entry.file_name());
    let mut out = Vec::new();
    let mut names = std::collections::HashSet::new();

    for entry in bounded_entries {
        if out.len() >= MAX_SKILLS {
            break;
        }
        let Ok(kind) = entry.file_type() else {
            continue;
        };
        if kind.is_symlink() {
            continue;
        }
        let path = entry.path();
        let (name, file) = if kind.is_dir() {
            (entry.file_name().to_string_lossy().to_string(), path.join("SKILL.md"))
        } else if kind.is_file() && path.extension().is_some_and(|ext| ext == "md") {
            (
                path.file_stem().map(|stem| stem.to_string_lossy().to_string()).unwrap_or_default(),
                path.clone(),
            )
        } else {
            continue;
        };
        if !valid_name(&name) || !within_skills_directory(&root, &file) {
            continue;
        }
        let Ok(info) = std::fs::symlink_metadata(&file) else {
            continue;
        };
        if info.file_type().is_symlink() || !info.is_file() || info.len() > MAX_SKILL_BYTES {
            continue;
        }
        // Open relative to a verified directory descriptor on Unix.
        // O_NOFOLLOW on a final file alone is insufficient when an attacker
        // can replace the *parent* directory between checks and open.
        let folder = kind.is_dir().then(|| entry.file_name());
        let top_level_name = entry.file_name();
        let filename = if kind.is_dir() {
            std::ffi::OsStr::new("SKILL.md")
        } else {
            top_level_name.as_os_str()
        };
        let handle = secure_open(dir, &root_metadata, folder.as_deref(), filename);
        let Ok(handle) = handle else { continue };
        let Ok(opened) = handle.metadata() else { continue };
        if !opened.is_file()
            || opened.len() > MAX_SKILL_BYTES
            || has_multiple_links(&handle).unwrap_or(true)
        {
            continue;
        }
        let mut text = String::new();
        if handle.take(MAX_SKILL_BYTES + 1).read_to_string(&mut text).is_ok()
            && text.len() as u64 <= MAX_SKILL_BYTES
            && names.insert(name.to_ascii_lowercase())
        {
            out.push(parse(&name, &text));
        }
    }
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

pub fn find(dir: &Path, name: &str) -> Option<Skill> {
    load_all(dir)
        .into_iter()
        .find(|skill| skill.name.eq_ignore_ascii_case(name))
}

pub(crate) fn review_target(dir: &Path, name: &str) -> anyhow::Result<String> {
    anyhow::ensure!(name_ok(name), "invalid skill name");
    if let Err(err) = std::fs::symlink_metadata(dir) {
        if err.kind() == std::io::ErrorKind::NotFound {
            return Ok(String::new());
        }
        return Err(err.into());
    }
    let root = validate_skills_root(dir)?;
    let entries = collect_bounded_entries(std::fs::read_dir(dir)?)
        .ok_or_else(|| anyhow::anyhow!("could not inspect the skills directory"))?;
    let filename = format!("{name}.md");
    let mut exists = false;
    for entry in entries {
        let key = entry.file_name();
        let key = key.to_string_lossy();
        if key == filename.as_str() {
            exists = true;
        } else {
            anyhow::ensure!(!key.eq_ignore_ascii_case(name) && !key.eq_ignore_ascii_case(&filename),
                "another skill or folder has this name");
        }
    }
    if !exists {
        return Ok(String::new());
    }
    let file = secure_open(dir, &root, None, std::ffi::OsStr::new(&filename))?;
    anyhow::ensure!(file.metadata()?.is_file() && !has_multiple_links(&file)?, "cannot review this skill file");
    let mut text = String::new();
    file.take(MAX_SKILL_BYTES + 1).read_to_string(&mut text)?;
    validate_skill_size(&text)?;
    anyhow::ensure!(!text.is_empty(), "cannot replace an empty skill file");
    Ok(text)
}

pub(crate) fn review_preview(text: &str) -> String {
    if text.is_empty() {
        return String::new();
    }
    let skill = parse("", text);
    format!("---\ndescription: {}\n---\n{}\n", skill.description, skill.body)
}

/// Write one new skill file. One that is already there is never replaced.
pub(crate) fn write(cfg: &crate::config::Config, name: &str, body: &str) -> anyhow::Result<()> {
    validate_skill_size(body)?;
    cfg.ensure_home()?;
    let dir = cfg.skills_dir();
    let _lock = lock_skill_writes(&cfg.home)?;
    let root = validate_skills_root(&dir)?;
    let filename = std::ffi::OsString::from(format!("{name}.md"));
    let existed = validate_entry_capacity(&dir, &filename)?;
    anyhow::ensure!(!existed, "a skill with this name is already there");
    put_skill_file(&dir, &filename, &root, body.as_bytes())?;
    Ok(())
}

/// Whether the part between the `---` lines at the top of a skill file has this line.
pub(crate) fn head_says(text: &str, line: &str) -> bool {
    let mut lines = text.lines();
    lines.next() == Some("---") && lines.take_while(|l| l.trim_end() != "---").any(|l| l.trim_end() == line)
}

/// Write a skill the owner approved, replacing one of the same name. The same directory checks as
/// [`write`] apply: no symlink root, no write outside the inventory.
pub(crate) fn write_locked(cfg: &crate::config::Config, name: &str, body: &str, _lock: &crate::config::ConfigLock) -> anyhow::Result<()> {
    anyhow::ensure!(name_ok(name), "invalid skill name");
    validate_skill_size(body)?;
    cfg.ensure_home()?;
    let dir = cfg.skills_dir();
    if !dir.exists() {
        std::fs::create_dir_all(&dir)?;
    }
    let root = validate_skills_root(&dir)?;
    let filename = std::ffi::OsString::from(format!("{name}.md"));
    let _ = validate_entry_capacity(&dir, &filename)?;
    put_skill_file(&dir, &filename, &root, body.as_bytes())?;
    Ok(())
}

/// Remove the file `load_all` would read for `name`. The name is never joined
/// onto the directory, and a symlink is left in place.
pub fn remove(dir: &Path, name: &str) -> std::io::Result<bool> {
    if !valid_name(name) || name.chars().any(|c| c == '/' || c == '\\') {
        return Ok(false);
    }
    let root = match std::fs::canonicalize(dir) {
        Ok(root) => root,
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(err) => return Err(err),
    };
    let Ok(entries) = std::fs::read_dir(dir) else {
        return Ok(false);
    };
    let mut entries: Vec<_> = entries.filter_map(|entry| entry.ok()).collect();
    entries.sort_by_key(|entry| entry.file_name());
    let mut seen = std::collections::HashSet::new();
    for entry in entries {
        let Ok(kind) = entry.file_type() else { continue };
        if kind.is_symlink() {
            continue;
        }
        let path = entry.path();
        let (skill_name, file) = if kind.is_dir() {
            (entry.file_name().to_string_lossy().to_string(), path.join("SKILL.md"))
        } else if kind.is_file() && path.extension().is_some_and(|ext| ext == "md") {
            (
                path.file_stem().map(|stem| stem.to_string_lossy().to_string()).unwrap_or_default(),
                path,
            )
        } else {
            continue;
        };
        if !valid_name(&skill_name) || !seen.insert(skill_name.to_ascii_lowercase()) {
            continue;
        }
        if !skill_name.eq_ignore_ascii_case(name) {
            continue;
        }
        let Ok(info) = std::fs::symlink_metadata(&file) else {
            return Ok(false);
        };
        if info.file_type().is_symlink() || !info.is_file() {
            return Ok(false);
        }
        let Ok(canonical) = std::fs::canonicalize(&file) else {
            return Ok(false);
        };
        if !canonical.starts_with(&root) {
            return Ok(false);
        }
        std::fs::remove_file(&canonical)?;
        if kind.is_dir() {
            // Only an empty folder goes. One with other files in it is the owner's.
            let _ = std::fs::remove_dir(entry.path());
        }
        return Ok(true);
    }
    Ok(false)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[cfg(windows)]
    #[test]
    fn windows_skill_loading_fails_closed_until_reparse_safe_open_is_available() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("top-level.md"), "# Top-level skill").unwrap();
        std::fs::create_dir(dir.path().join("nested")).unwrap();
        std::fs::write(dir.path().join("nested/SKILL.md"), "# Nested skill").unwrap();

        assert!(
            load_all(dir.path()).is_empty(),
            "Windows must not follow path-based skill opens while parent reparse races remain"
        );
    }

    #[cfg(windows)]
    #[test]
    fn windows_skill_writes_fail_closed_without_truncating_existing_files() {
        use std::ffi::OsStr;

        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("existing.md");
        std::fs::write(&path, "# Preserve this existing skill").unwrap();
        let expected_root = validate_skills_root(dir.path()).unwrap();

        let error = put_skill_file(dir.path(), OsStr::new("existing.md"), &expected_root, b"x")
            .expect_err("Windows skill writes must fail closed until handle-relative opens exist");
        assert_eq!(error.kind(), std::io::ErrorKind::Unsupported);
        assert_eq!(
            std::fs::read_to_string(path).unwrap(),
            "# Preserve this existing skill",
            "a failed save must not truncate the existing skill"
        );
    }

    #[cfg(unix)]
    #[test]
    fn secure_open_rejects_a_replaced_skills_root() {
        use std::ffi::OsStr;

        let parent = tempfile::tempdir().unwrap();
        let root = parent.path().join("skills");
        let original = parent.path().join("skills-original");
        let replacement = parent.path().join("replacement");
        std::fs::create_dir(&root).unwrap();
        std::fs::create_dir(&replacement).unwrap();
        std::fs::write(replacement.join("secret.md"), "# Replacement instructions").unwrap();
        let expected_root = std::fs::symlink_metadata(&root).unwrap();

        // Simulate a rename-and-replace after load_all has validated/enumerated the root.
        std::fs::rename(&root, &original).unwrap();
        std::fs::rename(&replacement, &root).unwrap();
        assert!(
            secure_open(&root, &expected_root, None, OsStr::new("secret.md")).is_err(),
            "a different real directory must not replace the enumerated root"
        );
    }

    #[cfg(unix)]
    #[test]
    fn skill_write_lock_uses_canonical_home_for_symlink_aliases() {
        use std::os::unix::fs::symlink;

        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        let alias = dir.path().join("home-alias");
        std::fs::create_dir_all(&home).unwrap();
        symlink(&home, &alias).unwrap();

        let held = lock_skill_writes_with_wait(&home, std::time::Duration::ZERO).unwrap();
        assert!(
            lock_skill_writes_with_wait(&alias, std::time::Duration::ZERO).is_err(),
            "a symlink alias must resolve to the same cross-process skills lock"
        );
        drop(held);

        let acquired = lock_skill_writes_with_wait(&alias, std::time::Duration::ZERO)
            .expect("the aliased lock is available after the original guard drops");
        drop(acquired);
    }

    #[test]
    fn capacity_check_uses_filesystem_case_semantics_for_existing_targets() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("Existing.md"), "# Existing").unwrap();
        let lowercase_resolves = std::fs::symlink_metadata(dir.path().join("existing.md")).is_ok();
        for index in 0..(MAX_SKILL_ENTRIES - 1) {
            std::fs::write(
                dir.path().join(format!("noise-{index:04}.txt")),
                "not a skill",
            ).unwrap();
        }
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), MAX_SKILL_ENTRIES);
        let result = validate_entry_capacity(dir.path(), std::ffi::OsStr::new("existing.md"));
        assert_eq!(
            result.is_ok(),
            lowercase_resolves,
            "updates should follow the filesystem's own case-sensitivity rules"
        );
        if lowercase_resolves {
            assert!(result.unwrap());
        } else {
            assert!(result.unwrap_err().to_string().contains("skills directory is full"));
        }
    }

    #[cfg(not(windows))]
    #[test]
    fn rejects_directories_with_more_entries_than_the_bounded_scan() {
        let dir = tempfile::tempdir().unwrap();
        for index in 0..=MAX_SKILL_ENTRIES {
            std::fs::write(
                dir.path().join(format!("noise-{index:04}.txt")),
                "not a skill",
            ).unwrap();
        }
        std::fs::write(dir.path().join("valid.md"), "# Valid skill").unwrap();
        assert!(load_all(dir.path()).is_empty());
    }

    #[test]
    fn directory_iteration_errors_fail_closed() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("valid.md"), "# Valid").unwrap();
        let entries = std::fs::read_dir(dir.path()).unwrap().chain(std::iter::once(Err(
            std::io::Error::other("injected directory iteration failure"),
        )));
        assert!(collect_bounded_entries(entries).is_none());
    }

    #[cfg(not(windows))]
    #[test]
    fn loads_local_skills_with_immutable_review_fingerprints() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("standup.md"),
            "---\ndescription: Write my daily standup\nversion: 1.2.0\nsource: local\ntools: shell, file_read\n---\n# Standup\nSteps...",
        ).unwrap();
        std::fs::create_dir(dir.path().join("trip")).unwrap();
        std::fs::write(dir.path().join("trip/SKILL.md"), "# Plan a trip\nAsk for dates first.").unwrap();
        std::fs::write(dir.path().join("ignored.txt"), "ignored").unwrap();
        let all = load_all(dir.path());
        assert_eq!(all.len(), 2);
        assert_eq!(all[0].description, "Write my daily standup");
        assert_eq!(all[0].version.as_deref(), Some("1.2.0"));
        assert_eq!(all[0].source.as_deref(), Some("local"));
        assert_eq!(all[0].declared_tools, ["shell", "file_read"]);
        assert_eq!(all[0].sha256.len(), 64);
        assert!(all[0].body.starts_with("# Standup"));
        assert_eq!(all[1].description, "Plan a trip");
        assert!(find(dir.path(), "TRIP").is_some());
        assert!(find(dir.path(), "nope").is_none());
        assert!(!remove(dir.path(), "../secret").unwrap());
        assert!(dir.path().join("standup.md").is_file());
        assert!(remove(dir.path(), "standup").unwrap());
        assert!(find(dir.path(), "standup").is_none());
        assert!(dir.path().join("trip/SKILL.md").is_file());
        assert!(!remove(dir.path(), "nope").unwrap());
    }

    #[cfg(not(windows))]
    #[test]
    fn crlf_preserves_metadata_but_keeps_original_content_digest() {
        let d = tempfile::tempdir().unwrap();
        let content = "---\r\ndescription: Windows task\r\nversion: 1.0\r\n---\r\n# Body";
        std::fs::write(d.path().join("windows.md"), content).unwrap();
        let result = load_all(d.path());
        assert_eq!(result.len(), 1);
        assert_eq!(result[0].description, "Windows task");
        assert_eq!(result[0].version.as_deref(), Some("1.0"));
        let raw_hash: String = Sha256::digest(content.as_bytes()).iter()
            .map(|b| format!("{b:02x}")).collect();
        assert_eq!(result[0].sha256, raw_hash);
    }

    #[cfg(not(windows))]
    #[test]
    fn unicode_long_descriptions_are_truncated_not_discarded() {
        let d = tempfile::tempdir().unwrap();
        let description = "é".repeat(160);
        std::fs::write(d.path().join("unicode.md"),
            format!("---\ndescription: {description}\n---\n# Body")).unwrap();
        let skills = load_all(d.path());
        assert_eq!(skills[0].description.chars().count(), 140);
        assert_eq!(skills[0].description, "é".repeat(140));
    }

    #[cfg(not(windows))]
    #[test]
    fn rejects_oversized_and_invalid_files() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("huge.md"), "z".repeat(MAX_SKILL_BYTES as usize + 1)).unwrap();
        std::fs::write(dir.path().join("normal.md"), "# Local file").unwrap();
        assert_eq!(load_all(dir.path()).len(), 1);
        assert_eq!(load_all(dir.path())[0].name, "normal");
    }

    #[cfg(not(windows))]
    #[test]
    fn case_folded_duplicates_do_not_shadow_other_skills() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(dir.path().join("Alpha.md"), "# First").unwrap();
        std::fs::write(dir.path().join("alpha.md"), "# Second").unwrap();
        std::fs::write(dir.path().join("beta.md"), "# Third").unwrap();
        let all = load_all(dir.path());
        assert_eq!(all.len(), 2);
        assert!(find(dir.path(), "ALPHA").is_some());
        assert!(find(dir.path(), "beta").is_some());
    }

    #[cfg(not(windows))]
    #[test]
    fn rejects_hardlinked_skill_files_for_loading_and_writing() {
        let dir = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let private = outside.path().join("private.md");
        let original = "# private content that must not become a skill";
        std::fs::write(&private, original).unwrap();
        let linked = dir.path().join("leaked.md");
        std::fs::hard_link(&private, &linked)
            .expect("the test filesystem must support hard links");

        assert!(
            load_all(dir.path()).is_empty(),
            "a hard link must not import a file whose canonical path is outside the skills root"
        );

        let root = validate_skills_root(dir.path()).unwrap();
        assert!(
            put_skill_file(dir.path(), std::ffi::OsStr::new("leaked.md"), &root, b"x").is_err(),
            "save must not truncate a hard-linked file outside the skills root"
        );
        assert_eq!(std::fs::read_to_string(private).unwrap(), original);
    }

    #[cfg(unix)]
    #[test]
    fn rejects_a_symlinked_skills_root() {
        use std::os::unix::fs::symlink;

        let home = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        std::fs::write(outside.path().join("outside.md"), "# Outside skill").unwrap();
        let skills = home.path().join("skills");
        symlink(outside.path(), &skills).unwrap();

        assert!(
            load_all(&skills).is_empty(),
            "a symlinked skills root must not redefine the trusted inventory boundary"
        );
    }

    #[cfg(unix)]
    #[test]
    fn ignores_symlinks_to_outside_skills_folder() {
        use std::os::unix::fs::symlink;
        let dir = tempfile::tempdir().unwrap();
        let other = tempfile::tempdir().unwrap();
        std::fs::write(other.path().join("secret.md"), "should not be read").unwrap();
        symlink(other.path().join("secret.md"), dir.path().join("escape.md")).unwrap();
        std::fs::create_dir(dir.path().join("nested")).unwrap();
        symlink(
            other.path().join("secret.md"),
            dir.path().join("nested/SKILL.md"),
        ).unwrap();
        assert!(load_all(dir.path()).is_empty());
    }

    #[cfg(unix)]
    #[test]
    fn an_edit_replaces_the_file_whole_and_leaves_no_other_behind() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        write(&cfg, "weekly", "the first version, which is the longer one").unwrap();
        // A reader that has the file open never sees half of the next version.
        let mut open = std::fs::File::open(cfg.skills_dir().join("weekly.md")).unwrap();
        let lock = lock_skill_writes(&cfg.home).unwrap();
        write_locked(&cfg, "weekly", "the second", &lock).unwrap();
        let mut seen = String::new();
        open.read_to_string(&mut seen).unwrap();
        assert_eq!(seen, "the first version, which is the longer one");
        assert_eq!(std::fs::read_to_string(cfg.skills_dir().join("weekly.md")).unwrap(), "the second");
        assert_eq!(std::fs::read_dir(cfg.skills_dir()).unwrap().count(), 1);
    }

    #[cfg(unix)]
    #[test]
    fn a_skill_that_heron_would_not_read_is_not_saved() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        write(&cfg, "s0", "text").unwrap();
        for n in 1..MAX_SKILLS {
            std::fs::write(cfg.skills_dir().join(format!("s{n}.md")), "text").unwrap();
        }
        assert_eq!(load_all(&cfg.skills_dir()).len(), MAX_SKILLS);
        let said = write(&cfg, "a-new-one", "text").unwrap_err().to_string();
        assert!(said.contains("128 skills"), "{said}");
        assert!(!cfg.skills_dir().join("a-new-one.md").exists());
        let lock = lock_skill_writes(&cfg.home).unwrap();
        write_locked(&cfg, "s5", "changed", &lock).unwrap();
    }
}

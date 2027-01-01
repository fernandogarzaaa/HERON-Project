//! Keep a test build off the account's real Heron directory.
//!
//! `default_home` follows `HERON_HOME`, then `HOME` via `dirs::home_dir()`. A
//! unit test that resolved that path opened `~/.heron/heron.db` and created a
//! SQLite trigger named `no_nevers`, which blocked later writes to
//! `deny_rules`. Tests have to pass a temporary directory. This module panics
//! if a test build opens anything under the real directory.
//!
//! The real directory is the account home from the password database (or the
//! Windows profile folder), not the `HOME` variable, so a test cannot aim the
//! check at a stand-in.

use rusqlite::{Connection, OpenFlags};
use std::path::{Component, Path, PathBuf};
use std::sync::OnceLock;

/// The account home, ignoring `HOME` and `HERON_HOME`.
pub(crate) fn account_home() -> Option<&'static Path> {
    static HOME: OnceLock<Option<PathBuf>> = OnceLock::new();
    HOME.get_or_init(account_home_uncached).as_deref()
}

/// `<account home>/.heron`, the directory a normal run opens.
pub(crate) fn real_data_dir() -> Option<PathBuf> {
    account_home().map(|home| home.join(".heron"))
}

/// Whether `path` is the real data directory or a file inside it.
pub(crate) fn is_real_data_path(path: &Path) -> bool {
    let roots = data_roots();
    if roots.is_empty() {
        return false;
    }
    candidates(path).iter().any(|candidate| roots.iter().any(|root| candidate == root || candidate.starts_with(root)))
}

/// Panic when a test build is about to open `path` and that path is inside the
/// real data directory. Production runs are unchanged.
#[track_caller]
pub(crate) fn refuse_real_data_dir(path: &Path) {
    if !isolation_enabled() || !is_real_data_path(path) {
        return;
    }
    let root = real_data_dir().unwrap_or_else(|| PathBuf::from(".heron"));
    panic!(
        "a test build refused to open {}: it is inside the real Heron directory {}. Point the test at a temporary directory instead of HERON_HOME, HOME, or dirs::home_dir()",
        path.display(),
        root.display()
    );
}

/// `Connection::open`, after the test-build check.
#[track_caller]
pub fn open_connection(path: impl AsRef<Path>) -> rusqlite::Result<Connection> {
    let path = path.as_ref();
    refuse_real_data_dir(path);
    Connection::open(path)
}

/// `Connection::open_with_flags`, after the test-build check.
#[track_caller]
pub(crate) fn open_connection_with_flags(path: impl AsRef<Path>, flags: OpenFlags) -> rusqlite::Result<Connection> {
    let path = path.as_ref();
    refuse_real_data_dir(path);
    Connection::open_with_flags(path, flags)
}

/// Whether this process may add entries to the operating system's credential store. A test run may
/// not: each test's temporary home gets a key of its own, and nothing would ever remove them. This
/// crate's own unit tests already use a stand-in (`config::vault_backend`), so they are let through.
pub(crate) fn may_write_vault() -> bool {
    cfg!(test) || !isolation_enabled()
}

/// Whether `home` is in the system's temporary folder. Such a home is thrown away with its files, and
/// an entry made for it in the credential store would stay behind.
pub(crate) fn is_temporary(home: &Path) -> bool {
    let mut roots = candidates(&std::env::temp_dir());
    #[cfg(unix)]
    roots.extend(candidates(Path::new("/tmp")));
    // A temporary folder set to a drive's root says nothing about what is in it.
    roots.retain(|root| root.parent().is_some());
    candidates(home).iter().any(|home| roots.iter().any(|root| home.starts_with(root)))
}

pub(crate) fn isolation_enabled() -> bool {
    if std::env::var_os("HERON_TEST_ISOLATION").is_some() {
        return true;
    }
    // Cargo sets this for tests and benchmarks, and a `heron` binary started
    // from those tests inherits it. `cargo run` does not set it.
    if std::env::var_os("CARGO_TARGET_TMPDIR").is_some() {
        return true;
    }
    static HARNESS: OnceLock<bool> = OnceLock::new();
    *HARNESS.get_or_init(|| {
        // `cfg(test)` is set only while this crate is compiled as its own unit
        // tests. Integration tests and `--bin` tests link the library without
        // it, and Cargo runs those harnesses from `target/<profile>/deps/`.
        cfg!(test)
            || std::env::current_exe().ok().and_then(|exe| exe.parent().and_then(|dir| dir.file_name().map(|name| name == "deps"))).unwrap_or(false)
    })
}

fn data_roots() -> Vec<PathBuf> {
    let mut homes = Vec::new();
    if let Some(home) = account_home() {
        push_unique(&mut homes, home.to_path_buf());
    }
    // `dirs` can name the account home differently from the password database
    // (and from `HOME`). Protect that spelling too, or a test that follows
    // `dirs::home_dir()` writes the real directory while the guard looks elsewhere.
    if let Some(home) = dirs::home_dir() {
        push_unique(&mut homes, home);
    }
    let mut roots = Vec::new();
    for home in homes {
        let root = lexical_absolute(&home.join(".heron"));
        push_unique(&mut roots, root.clone());
        if let Ok(canon) = dunce::canonicalize(&root) {
            push_unique(&mut roots, lexical_absolute(&canon));
        } else if let Ok(canon_home) = dunce::canonicalize(&home) {
            push_unique(&mut roots, lexical_absolute(&canon_home.join(".heron")));
        }
    }
    roots
}

fn candidates(path: &Path) -> Vec<PathBuf> {
    let mut out = Vec::new();
    let mut queue = vec![lexical_absolute(path)];
    let mut steps = 0;
    while let Some(current) = queue.pop() {
        if out.iter().any(|seen: &PathBuf| seen == &current) {
            continue;
        }
        out.push(current.clone());
        steps += 1;
        if steps > 8 {
            break;
        }
        if let Ok(canon) = dunce::canonicalize(&current) {
            let canon = lexical_absolute(&canon);
            if canon != current {
                queue.push(canon);
            }
        }
        if let Some(resolved) = resolve_symlink_ancestor(&current) {
            let resolved = lexical_absolute(&resolved);
            if resolved != current {
                queue.push(resolved);
            }
        }
    }
    out
}

/// The nearest existing ancestor, with a symlink replaced by its target, plus
/// the path components below it. A file that does not exist yet is still judged
/// by the directory it would be created in.
fn resolve_symlink_ancestor(path: &Path) -> Option<PathBuf> {
    let mut suffix = Vec::new();
    let mut cursor = path.to_path_buf();
    loop {
        match std::fs::symlink_metadata(&cursor) {
            Ok(meta) if meta.file_type().is_symlink() => {
                let target = std::fs::read_link(&cursor).ok()?;
                let base = if target.is_absolute() { target } else { cursor.parent().unwrap_or(Path::new(".")).join(target) };
                return Some(join_suffix(base, &suffix));
            }
            Ok(_) => {
                if suffix.is_empty() {
                    return None;
                }
                let canon = dunce::canonicalize(&cursor).ok()?;
                return Some(join_suffix(canon, &suffix));
            }
            Err(_) => {
                let name = cursor.file_name()?.to_os_string();
                let parent = cursor.parent()?.to_path_buf();
                if parent.as_os_str().is_empty() || parent == cursor {
                    return None;
                }
                suffix.push(name);
                cursor = parent;
            }
        }
    }
}

fn join_suffix(mut base: PathBuf, suffix: &[std::ffi::OsString]) -> PathBuf {
    for part in suffix.iter().rev() {
        base.push(part);
    }
    base
}

fn lexical_absolute(path: &Path) -> PathBuf {
    let abs = if path.is_absolute() { path.to_path_buf() } else { std::env::current_dir().map(|dir| dir.join(path)).unwrap_or_else(|_| path.to_path_buf()) };
    let mut out = PathBuf::new();
    for component in abs.components() {
        match component {
            Component::CurDir => {}
            Component::ParentDir => {
                out.pop();
            }
            Component::Prefix(_) | Component::RootDir | Component::Normal(_) => out.push(component.as_os_str()),
        }
    }
    dunce::simplified(&out).to_path_buf()
}

fn push_unique(paths: &mut Vec<PathBuf>, path: PathBuf) {
    if !paths.iter().any(|seen| seen == &path) {
        paths.push(path);
    }
}

#[cfg(unix)]
fn account_home_uncached() -> Option<PathBuf> {
    passwd_home().or_else(|| std::env::var_os("HOME").map(PathBuf::from)).filter(|path| !path.as_os_str().is_empty())
}

#[cfg(unix)]
fn passwd_home() -> Option<PathBuf> {
    use std::os::unix::ffi::OsStrExt;
    let mut size = 16 * 1024;
    for _ in 0..4 {
        let mut buf = vec![0u8; size];
        // `getpwuid_r` writes into `pwd` and `buf`. Zeroed memory is the
        // buffer the call fills; nothing is read from it before that.
        let mut pwd = unsafe { std::mem::zeroed::<libc::passwd>() };
        let mut result: *mut libc::passwd = std::ptr::null_mut();
        let rc = unsafe { libc::getpwuid_r(libc::getuid(), &mut pwd, buf.as_mut_ptr().cast(), buf.len(), &mut result) };
        if rc == libc::ERANGE {
            size = size.saturating_mul(2);
            continue;
        }
        if rc != 0 || result.is_null() {
            return None;
        }
        let dir = unsafe { (*result).pw_dir };
        if dir.is_null() {
            return None;
        }
        let bytes = unsafe { std::ffi::CStr::from_ptr(dir) }.to_bytes();
        if bytes.is_empty() {
            return None;
        }
        return Some(PathBuf::from(std::ffi::OsStr::from_bytes(bytes)));
    }
    None
}

#[cfg(windows)]
fn account_home_uncached() -> Option<PathBuf> {
    // `dirs` reads the profile known folder on Windows, not `USERPROFILE`,
    // so a test that changes the variable cannot hide the real directory.
    dirs::home_dir().filter(|path| !path.as_os_str().is_empty())
}

#[cfg(not(any(unix, windows)))]
fn account_home_uncached() -> Option<PathBuf> {
    std::env::var_os("HOME").map(PathBuf::from).filter(|path| !path.as_os_str().is_empty())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_home_in_the_temporary_folder_is_temporary() {
        let dir = tempfile::tempdir().unwrap();
        assert!(is_temporary(&dir.path().join("not/made/yet")));
        assert!(is_temporary(&dunce::canonicalize(dir.path()).unwrap()));
        if let Some(real) = real_data_dir() {
            assert!(!is_temporary(&real));
        }
    }

    const NO_NEVERS: &str = "CREATE TRIGGER no_nevers BEFORE UPDATE ON kv WHEN NEW.k = 'deny_rules' BEGIN SELECT RAISE(ABORT, 'the disk is full'); END;";

    /// A path inside the real data directory that only this test uses.
    ///
    /// Heron may be running on this account while the tests run, and it adds files to that directory
    /// at any time. So a test never compares or clears the directory: it asks for a name nobody else
    /// has, and on the way out removes that name and nothing else.
    struct OwnPath(PathBuf);

    impl OwnPath {
        fn new(suffix: &str) -> Self {
            let root = real_data_dir().expect("the account home");
            let path = root.join(format!("heron-isolation-test-{}{suffix}", uuid::Uuid::new_v4().simple()));
            assert!(std::fs::symlink_metadata(&path).is_err(), "{} is already there", path.display());
            Self(path)
        }

        /// The path, and the files SQLite puts beside a database of that name.
        fn files(&self) -> Vec<PathBuf> {
            ["", "-journal", "-wal", "-shm"]
                .iter()
                .map(|end| {
                    let mut name = self.0.clone().into_os_string();
                    name.push(end);
                    PathBuf::from(name)
                })
                .collect()
        }

        fn assert_untouched(&self) {
            for file in self.files() {
                assert!(std::fs::symlink_metadata(&file).is_err(), "the refused call created {}", file.display());
            }
        }
    }

    impl Drop for OwnPath {
        /// Only a broken guard leaves something here. Single files only, never a folder.
        fn drop(&mut self) {
            for file in self.files() {
                let _ = std::fs::remove_file(file);
            }
        }
    }

    #[test]
    fn the_real_data_directory_is_the_account_home() {
        let home = account_home().expect("the account home");
        let root = real_data_dir().unwrap();
        assert_eq!(root, home.join(".heron"));
        assert!(is_real_data_path(&root));
        assert!(is_real_data_path(&root.join("heron.db")));
        assert!(is_real_data_path(&root.join("backups").join("heron-before-upgrade.db")));
        assert!(!is_real_data_path(&home.join(".heron-extra").join("heron.db")));
        assert!(!is_real_data_path(&home.join("Heron").join("notes.md")));
    }

    #[test]
    fn a_temporary_directory_named_heron_still_opens() {
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join(".heron");
        std::fs::create_dir_all(&home).unwrap();
        let db = home.join("heron.db");
        assert!(!is_real_data_path(&db));
        let conn = open_connection(&db).unwrap();
        conn.execute_batch("CREATE TABLE kv(k TEXT PRIMARY KEY, v TEXT); INSERT INTO kv(k, v) VALUES ('deny_rules', '[]');").unwrap();
        conn.execute_batch(NO_NEVERS).unwrap();
        let blocked = conn.execute("UPDATE kv SET v = '[\"web_fetch:*\"]' WHERE k = 'deny_rules'", []);
        assert!(blocked.is_err(), "the fixture trigger still blocks deny_rules writes in a temporary database");
    }

    #[test]
    fn a_test_build_panics_before_reading_a_secret_from_the_real_home() {
        let own = OwnPath::new("");
        let cfg = crate::config::Config { home: own.0.clone(), ..crate::config::Config::default() };
        let refused = |read: &dyn Fn()| {
            let caught = std::panic::catch_unwind(std::panic::AssertUnwindSafe(read));
            let text = panic_text(caught.expect_err("a secret read of the real home must panic"));
            assert!(text.contains("refused to open") && text.contains(".heron"), "{text}");
        };
        refused(&|| {
            let _ = cfg.secret("api_key");
        });
        // Without a credential store this answers "nothing saved" and reads nothing.
        if cfg.vault_available() {
            refused(&|| {
                let _ = cfg.vault_only_secret_checked("oauth_microsoft_client_id");
            });
        }
        own.assert_untouched();
    }

    #[test]
    fn a_test_build_panics_before_opening_the_real_database() {
        // Not `heron.db` itself: with a broken guard this call opens what it names.
        // `the_real_data_directory_is_the_account_home` covers that name without opening it.
        let own = OwnPath::new(".db");
        let caught = std::panic::catch_unwind(|| {
            let _ = open_connection(&own.0);
        });
        let text = panic_text(caught.expect_err("opening the real data directory must panic"));
        assert!(text.contains("refused to open") && text.contains(".heron"), "{text}");
        own.assert_untouched();
    }

    #[cfg(unix)]
    #[test]
    fn a_symlink_to_the_real_data_directory_is_refused() {
        let root = real_data_dir().expect("the account home");
        let dir = tempfile::tempdir().unwrap();
        let link = dir.path().join("alias");
        std::os::unix::fs::symlink(&root, &link).unwrap();
        assert!(is_real_data_path(&link));
        assert!(is_real_data_path(&link.join("heron.db")));
        let own = OwnPath::new(".db");
        let caught = std::panic::catch_unwind(|| {
            let _ = open_connection(link.join(own.0.file_name().unwrap()));
        });
        let text = panic_text(caught.expect_err("opening through the link must panic"));
        assert!(text.contains("refused to open"), "{text}");
        own.assert_untouched();
    }

    #[test]
    fn leaving_a_test_removes_only_what_it_named() {
        // The same cleanup, in a temporary folder, with files a running Heron would add meanwhile.
        let dir = tempfile::tempdir().unwrap();
        let own = OwnPath(dir.path().join("mine.db"));
        std::fs::create_dir(dir.path().join("copies")).unwrap();
        for name in ["heron.db", "heron.db-wal", "mine.db", "mine.db-wal", "mine.db.keep", "copies/note.txt"] {
            std::fs::write(dir.path().join(name), "x").unwrap();
        }
        drop(own);
        for kept in ["heron.db", "heron.db-wal", "mine.db.keep", "copies/note.txt"] {
            assert!(dir.path().join(kept).exists(), "{kept} was removed");
        }
        for gone in ["mine.db", "mine.db-wal"] {
            assert!(!dir.path().join(gone).exists(), "{gone} was left behind");
        }
    }

    fn panic_text(payload: Box<dyn std::any::Any + Send>) -> String {
        if let Some(text) = payload.downcast_ref::<String>() {
            return text.clone();
        }
        if let Some(text) = payload.downcast_ref::<&str>() {
            return (*text).to_string();
        }
        String::new()
    }
}

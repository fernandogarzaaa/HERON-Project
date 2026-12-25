//! A credential store for a Heron on a Linux server, where there is no Keychain.
//!
//! It is on when `HERON_VAULT_KEY_FILE` names a key file. Secrets are then kept encrypted in
//! `<home>/vault.json`, so a backup or a copy of the Heron folder gives nothing away without the
//! key. The key belongs in a folder of its own outside the Heron folder. The agent can reach neither:
//! that folder counts as one of Heron's own ([`crate::permissions::heron_homes`]).
//!
//! It does not protect against someone who controls the running server: Heron itself has to be able
//! to read the key.

use anyhow::{bail, Context, Result};
use serde_json::{Map, Value};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

pub const KEY_FILE_ENV: &str = "HERON_VAULT_KEY_FILE";
const FILE: &str = "vault.json";
static WRITES: Mutex<()> = Mutex::new(());

/// The key file the owner set, if any. macOS and Windows have a store of their own.
pub fn key_file() -> Option<PathBuf> {
    if cfg!(any(target_os = "macos", windows)) {
        return None;
    }
    std::env::var_os(KEY_FILE_ENV).filter(|v| !v.is_empty()).map(PathBuf::from)
}

/// The folder that holds the key, which no agent may read.
pub fn key_folder() -> Option<PathBuf> {
    key_file()?.parent().filter(|p| p.parent().is_some()).map(Path::to_path_buf)
}

/// The vault of one Heron home, opened with the key in `key_file`.
pub struct FileVault {
    path: PathBuf,
    key: String,
}

impl FileVault {
    pub fn open(home: &Path, key_file: &Path) -> Result<FileVault> {
        if !key_file.is_absolute() {
            bail!("{KEY_FILE_ENV} must be a full path");
        }
        if key_file.starts_with(home) {
            bail!("the vault key must be kept outside the Heron folder, or a copy of the folder would hold both");
        }
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mode = std::fs::metadata(key_file).with_context(|| format!("reading the vault key {}", key_file.display()))?.permissions().mode();
            // Its group may read it: a server's key belongs to root and is readable by Heron's group.
            if mode & 0o037 != 0 {
                bail!("{} can be read or changed by other accounts (mode {:o}). Run: chmod 640 {}", key_file.display(), mode & 0o777, key_file.display());
            }
        }
        let key = std::fs::read_to_string(key_file).with_context(|| format!("reading the vault key {}", key_file.display()))?.trim().to_string();
        if key.len() != 64 || !key.bytes().all(|b| b.is_ascii_hexdigit()) {
            bail!("{} does not hold a vault key (64 hex digits, as made by `openssl rand -hex 32`)", key_file.display());
        }
        Ok(FileVault { path: home.join(FILE), key })
    }

    fn entries(&self) -> Result<Map<String, Value>> {
        match std::fs::read_to_string(&self.path) {
            Ok(text) => serde_json::from_str(&text).with_context(|| format!("{} is damaged; it was left as it is", self.path.display())),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Map::new()),
            Err(e) => Err(e).with_context(|| format!("reading {}", self.path.display())),
        }
    }

    pub fn read(&self, name: &str) -> Result<Option<String>> {
        match self.entries()?.get(name) {
            None => Ok(None),
            Some(stored) => self.unseal(name, stored).map(Some),
        }
    }

    /// Whether every saved entry opens with this key.
    pub fn check(&self) -> Result<()> {
        self.entries()?.iter().try_for_each(|(name, stored)| self.unseal(name, stored).map(drop))
    }

    /// The name is sealed with the value, so one entry cannot be put in another's place.
    fn unseal(&self, name: &str, stored: &Value) -> Result<String> {
        let stored = stored.as_str().filter(|s| crate::fieldcrypt::is_sealed(s)).with_context(|| format!("the vault entry {name} is damaged"))?;
        let plain = crate::fieldcrypt::try_open(&self.key, stored).map_err(|()| anyhow::anyhow!("the vault entry {name} does not open with this key"))?;
        let (saved_name, value): (String, String) = serde_json::from_str(&plain).with_context(|| format!("the vault entry {name} is damaged"))?;
        if saved_name != name {
            bail!("the vault entry {name} belongs to {saved_name}");
        }
        Ok(value)
    }

    pub fn write(&self, name: &str, value: &str) -> Result<()> {
        let plain = serde_json::to_string(&(name, value))?;
        let sealed = crate::fieldcrypt::seal(&self.key, &plain).map_err(|()| anyhow::anyhow!("the vault entry {name} could not be encrypted"))?;
        self.change(|all| {
            all.insert(name.to_string(), Value::String(sealed));
        })
    }

    pub fn delete(&self, name: &str) -> Result<()> {
        self.change(|all| {
            all.remove(name);
        })
    }

    /// One read-modify-write at a time, across processes too, finished with a rename so a stop
    /// half-way leaves the old file.
    fn change(&self, edit: impl FnOnce(&mut Map<String, Value>)) -> Result<()> {
        use std::io::Write;
        let _one = WRITES.lock().unwrap_or_else(|e| e.into_inner());
        let lock = private_file(&self.path.with_extension("lock"), false)?;
        lock.lock().context("locking the vault")?;
        let mut all = self.entries()?;
        edit(&mut all);
        let tmp = self.path.with_extension(format!("tmp-{}", uuid::Uuid::new_v4().simple()));
        let saved = (|| -> Result<()> {
            let mut file = private_file(&tmp, true)?;
            file.write_all(serde_json::to_string_pretty(&all)?.as_bytes())?;
            file.sync_all()?;
            std::fs::rename(&tmp, &self.path)?;
            Ok(())
        })();
        if saved.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        saved.with_context(|| format!("saving {}", self.path.display()))
    }
}

/// A file only this account can read.
pub(crate) fn private_file(path: &Path, new: bool) -> Result<std::fs::File> {
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).create_new(new).truncate(false);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options.open(path).with_context(|| format!("opening {}", path.display()))
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    fn key_at(path: &Path, key: &str, mode: u32) {
        std::fs::write(path, format!("{key}\n")).unwrap();
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(mode)).unwrap();
    }

    fn vault() -> (tempfile::TempDir, PathBuf, PathBuf) {
        let dir = tempfile::tempdir().unwrap();
        let (home, key) = (dir.path().join("home"), dir.path().join("vault.key"));
        std::fs::create_dir(&home).unwrap();
        key_at(&key, &"ab".repeat(32), 0o640);
        (dir, home, key)
    }

    #[test]
    fn secrets_come_back_and_the_file_shows_none_of_them() {
        let (_dir, home, key) = vault();
        let v = FileVault::open(&home, &key).unwrap();
        assert_eq!(v.read("api_key").unwrap(), None);
        // A value that looks encrypted already is still encrypted.
        for value in ["sk-very-secret", "enc1:not really", ""] {
            v.write("api_key", value).unwrap();
            assert_eq!(FileVault::open(&home, &key).unwrap().read("api_key").unwrap().as_deref(), Some(value));
            let file = std::fs::read_to_string(home.join(FILE)).unwrap();
            assert!(value.is_empty() || !file.contains(value), "{file}");
        }
        assert_eq!(std::fs::metadata(home.join(FILE)).unwrap().permissions().mode() & 0o777, 0o600);
        v.write("other", "stays").unwrap();
        v.delete("api_key").unwrap();
        assert_eq!((v.read("api_key").unwrap(), v.read("other").unwrap().as_deref()), (None, Some("stays")));
    }

    #[test]
    fn another_key_a_moved_entry_and_a_damaged_file_are_errors_and_nothing_is_lost() {
        let (dir, home, key) = vault();
        let v = FileVault::open(&home, &key).unwrap();
        v.write("mail", "one").unwrap();
        v.write("bank", "two").unwrap();
        v.check().unwrap();

        let other = dir.path().join("other.key");
        key_at(&other, &"cd".repeat(32), 0o600);
        let wrong = FileVault::open(&home, &other).unwrap();
        assert!(wrong.read("mail").is_err() && wrong.check().is_err());

        let mut all = v.entries().unwrap();
        let bank = all["bank"].clone();
        all.insert("mail".into(), bank);
        std::fs::write(home.join(FILE), serde_json::to_string(&all).unwrap()).unwrap();
        assert!(v.read("mail").unwrap_err().to_string().contains("belongs to bank"));

        std::fs::write(home.join(FILE), "{broken").unwrap();
        assert!(v.read("bank").is_err() && v.write("bank", "three").is_err());
        assert_eq!(std::fs::read_to_string(home.join(FILE)).unwrap(), "{broken");
    }

    #[test]
    fn a_key_others_can_read_a_bad_key_or_one_in_the_heron_folder_is_refused() {
        let (_dir, home, key) = vault();
        key_at(&key, &"ab".repeat(32), 0o644);
        assert!(FileVault::open(&home, &key).err().unwrap().to_string().contains("chmod 640"));
        key_at(&key, "short", 0o600);
        assert!(FileVault::open(&home, &key).is_err());
        let inside = home.join("vault.key");
        key_at(&inside, &"ab".repeat(32), 0o600);
        assert!(FileVault::open(&home, &inside).is_err());
        assert!(FileVault::open(&home, Path::new("vault.key")).is_err());
        assert!(FileVault::open(&home, &home.join("../missing.key")).is_err());
    }
}

//! Heron's own password vault: logins the owner typed in or imported, for signing in to websites.
//!
//! Each login is sealed with one key that is kept only in the operating system's credential store.
//! The seal also covers the login's id, its label and its site, so an entry that was moved to another
//! id, renamed or edited to another site outside Heron does not open. Beside the seal, on disk
//! (`<HERON_HOME>/passwords.json`), are the id, the label and the site.
//!
//! An id is made from the site. A label from an import is shown to the owner only, because a site may
//! have chosen it; a label the owner typed may also be shown to the model.
//!
//! The vault never hands a password back to the app. Only [`read`] opens one, for the login broker.

use crate::config::Config;
use crate::login_broker::{LoginEntry, LoginRef, Origin, Registry, Secret, SiteBinding, VaultItem, VaultLogin};
use aes_gcm::aead::{Aead, KeyInit, Payload};
use aes_gcm::{Aes256Gcm, Nonce};
use anyhow::{anyhow, bail, Result};
use base64::Engine;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard};
use zeroize::Zeroizing;

const VAULT_FILE: &str = "passwords.json";
const KEY_NAME: &str = "login_vault_key";
const VERSION: u32 = 1;
pub const MAX_LOGINS: usize = 5_000;
const MAX_USERNAME: usize = 320;
const MAX_PASSWORD: usize = 1_024;

/// One change at a time, to this file and to `logins.json`, which share their ids.
static CHANGES: Mutex<()> = Mutex::new(());

pub fn change_lock() -> MutexGuard<'static, ()> {
    CHANGES.lock().unwrap_or_else(|e| e.into_inner())
}

pub fn vault_path(home: &Path) -> PathBuf {
    home.join(VAULT_FILE)
}

/// One login as it is on disk.
#[derive(Clone, Serialize, Deserialize)]
struct Sealed {
    id: LoginRef,
    label: String,
    /// The owner typed the label. False for one that came from an import.
    #[serde(default)]
    named: bool,
    site: Origin,
    sealed: String,
}

impl Sealed {
    /// What the seal covers besides the secret. Each part carries its length, so two different
    /// logins never read the same.
    fn bound_to(&self) -> Vec<u8> {
        let mut out = b"heron-login-v1".to_vec();
        for part in [self.id.as_str(), &self.label, if self.named { "named" } else { "imported" }, self.site.as_str()] {
            put(&mut out, part);
        }
        out
    }

    fn close(&mut self, key: &Key, username: &str, password: &str) -> Result<()> {
        let shut = || anyhow!("the login could not be sealed");
        // Written by hand: nothing that holds a secret here can be serialized by accident.
        let mut plain = Zeroizing::new(Vec::with_capacity(username.len() + password.len() + 8));
        put(&mut plain, username);
        put(&mut plain, password);
        // A fresh nonce for every seal, from the hash of two random ids.
        let nonce = random_32();
        let cipher = Aes256Gcm::new_from_slice(&key.0[..]).map_err(|_| shut())?;
        let ct = cipher.encrypt(Nonce::from_slice(&nonce[..12]), Payload { msg: &plain, aad: &self.bound_to() }).map_err(|_| shut())?;
        let mut packed = nonce[..12].to_vec();
        packed.extend(ct);
        self.sealed = base64::engine::general_purpose::STANDARD.encode(packed);
        Ok(())
    }

    fn open(&self, key: &Key) -> Result<Inside> {
        let shut = || anyhow!("the saved login \u{201c}{}\u{201d} cannot be opened: it was changed outside Heron or belongs to another vault", self.id.as_str());
        let packed = base64::engine::general_purpose::STANDARD.decode(&self.sealed).map_err(|_| shut())?;
        if packed.len() < 12 {
            return Err(shut());
        }
        let (nonce, ct) = packed.split_at(12);
        let cipher = Aes256Gcm::new_from_slice(&key.0[..]).map_err(|_| shut())?;
        let plain = Zeroizing::new(cipher.decrypt(Nonce::from_slice(nonce), Payload { msg: ct, aad: &self.bound_to() }).map_err(|_| shut())?);
        let mut rest = plain.as_slice();
        let (Some(username), Some(password)) = (get(&mut rest), get(&mut rest)) else { return Err(shut()) };
        Ok(Inside { username, password })
    }
}

fn put(out: &mut Vec<u8>, part: &str) {
    out.extend((part.len() as u32).to_be_bytes());
    out.extend(part.as_bytes());
}

fn get(from: &mut &[u8]) -> Option<Zeroizing<String>> {
    let (len, rest) = from.split_first_chunk::<4>()?;
    let (part, rest) = rest.split_at_checked(u32::from_be_bytes(*len) as usize)?;
    *from = rest;
    Some(Zeroizing::new(std::str::from_utf8(part).ok()?.to_string()))
}

fn random_32() -> Zeroizing<[u8; 32]> {
    use sha2::Digest;
    let seed = Zeroizing::new([*uuid::Uuid::new_v4().as_bytes(), *uuid::Uuid::new_v4().as_bytes()].concat());
    Zeroizing::new(sha2::Sha256::digest(seed.as_slice()).into())
}

#[derive(Default, Serialize, Deserialize)]
struct File {
    #[serde(default)]
    version: u32,
    #[serde(default)]
    logins: Vec<Sealed>,
}

/// What is inside a seal.
struct Inside {
    username: Zeroizing<String>,
    password: Zeroizing<String>,
}

impl File {
    fn load(home: &Path) -> Result<File> {
        let path = vault_path(home);
        let text = match std::fs::read_to_string(&path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(File { version: VERSION, logins: vec![] }),
            Err(e) => return Err(e.into()),
        };
        let file: File = serde_json::from_str(&text).map_err(|_| anyhow!("the password vault ({}) could not be read", path.display()))?;
        if file.version != VERSION {
            bail!("the password vault was written by a newer Heron. Update Heron to use it.");
        }
        Ok(file)
    }

    fn save(&self, home: &Path) -> Result<()> {
        use std::io::Write;
        std::fs::create_dir_all(home)?;
        let path = vault_path(home);
        let tmp = home.join(format!("{VAULT_FILE}.tmp-{}", uuid::Uuid::new_v4().simple()));
        let written = (|| -> Result<()> {
            let mut options = std::fs::OpenOptions::new();
            options.write(true).create_new(true);
            #[cfg(unix)]
            {
                use std::os::unix::fs::OpenOptionsExt;
                options.mode(0o600);
            }
            let mut out = options.open(&tmp)?;
            out.write_all(&serde_json::to_vec_pretty(self)?)?;
            out.sync_all()?;
            std::fs::rename(&tmp, &path)?;
            Ok(())
        })();
        if written.is_err() {
            let _ = std::fs::remove_file(&tmp);
        }
        written
    }
}

/// The vault's logins as registry entries, for the broker. No secret and no key is touched.
pub(crate) fn entries(home: &Path) -> Result<Vec<LoginEntry>> {
    Ok(File::load(home)?.logins.into_iter().map(|s| LoginEntry { id: s.id, label: s.label, site: SiteBinding { origin: s.site }, vault: VaultItem::Heron { named: s.named } }).collect())
}

// ---------------- the key ----------------

struct Key(Zeroizing<[u8; 32]>);

fn parse_key(text: &str) -> Option<Key> {
    let text = text.trim();
    if text.len() != 64 || !text.is_ascii() {
        return None;
    }
    let mut out = Zeroizing::new([0u8; 32]);
    for (i, byte) in out.iter_mut().enumerate() {
        *byte = u8::from_str_radix(&text[i * 2..i * 2 + 2], 16).ok()?;
    }
    Some(Key(out))
}

/// The saved key. `None` only when the credential store answered that there is none.
fn saved_key(cfg: &Config) -> Result<Option<Key>> {
    match cfg.vault_only_secret_checked(KEY_NAME)?.map(Zeroizing::new) {
        None => Ok(None),
        Some(text) => parse_key(&text).map(Some).ok_or_else(|| anyhow!("the password vault's key in {} is damaged, so the vault cannot be opened", cfg.secret_storage())),
    }
}

fn existing_key(cfg: &Config) -> Result<Key> {
    saved_key(cfg)?.ok_or_else(|| anyhow!("the password vault's key is no longer in {}, so its passwords cannot be opened. Remove these logins and add them again.", cfg.secret_storage()))
}

/// The key for adding to `file`. A new one is made only for an empty vault: a second key would leave
/// the logins sealed with the first one shut for good.
fn key_for(cfg: &Config, file: &File) -> Result<Key> {
    if !file.logins.is_empty() {
        return existing_key(cfg);
    }
    if let Some(key) = saved_key(cfg)? {
        return Ok(key);
    }
    let text = Zeroizing::new(random_32().iter().map(|b| format!("{b:02x}")).collect::<String>());
    cfg.store_vault_only_secret(KEY_NAME, &text)?;
    parse_key(&text).ok_or_else(|| anyhow!("the password vault's key could not be made"))
}

/// Open one login for the broker. The caller has already checked the page against `entry`.
pub(crate) fn read(cfg: &Config, entry: &LoginEntry) -> Result<VaultLogin> {
    let file = File::load(&cfg.home)?;
    let found = file.logins.iter().find(|s| s.id == entry.id && s.site == entry.site.origin).ok_or_else(|| anyhow!("that login is no longer in the password vault"))?;
    let mut inside = found.open(&existing_key(cfg)?)?;
    Ok(VaultLogin { username: Secret::new(std::mem::take(&mut *inside.username)), password: Secret::new(std::mem::take(&mut *inside.password)) })
}

// ---------------- labels and ids ----------------

/// A label for the owner's list and the approval: one plain line, without hidden characters, and
/// without the username or the password, which some exports put in the name.
pub(crate) fn clean_label(raw: &str, username: &str, password: &str, site: &Origin) -> String {
    let (text, _) = crate::hidden_text::strip(raw);
    let mut text: String = text.chars().map(|c| if c.is_control() || matches!(c, '<' | '>' | '"' | '\u{201c}' | '\u{201d}') { ' ' } else { c }).collect();
    let username = username.trim();
    if username.chars().count() >= 3 {
        text = without(&text, username);
        text = text.replace("()", " ").replace("[]", " ");
    }
    let text = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let text = text.trim_matches(|c: char| c.is_whitespace() || matches!(c, '-' | ',' | ':' | '|'));
    let text: String = text.chars().take(60).collect();
    let text = text.trim();
    if text.is_empty() || (!password.is_empty() && raw.contains(password)) {
        return site.host().chars().take(60).collect();
    }
    text.to_string()
}

/// `text` without any copy of `word`, whatever its case.
fn without(text: &str, word: &str) -> String {
    match regex::RegexBuilder::new(&regex::escape(word)).case_insensitive(true).build() {
        Ok(found) => found.replace_all(text, "").into_owned(),
        Err(_) => String::new(),
    }
}

/// An id for the model to name, made from the site and nothing an export or a page chose.
fn id_from(site: &Origin, taken: &std::collections::HashSet<String>) -> LoginRef {
    let mut slug = String::new();
    let host = site.host();
    for c in host.strip_prefix("www.").unwrap_or(host).chars() {
        if c.is_ascii_alphanumeric() {
            slug.push(c.to_ascii_lowercase());
        } else if !slug.is_empty() && !slug.ends_with('-') {
            slug.push('-');
        }
    }
    slug.truncate(40);
    let slug = slug.trim_matches('-');
    let base = if slug.is_empty() { "login" } else { slug };
    let id = std::iter::once(base.to_string()).chain((2..).map(|n| format!("{base}-{n}"))).find(|id| !taken.contains(id)).expect("some number is free");
    LoginRef::parse(&id).expect("a slug is a valid id")
}

/// Whether a username and password can be saved, for marking rows of an import.
pub(crate) fn fits(username: &str, password: &str) -> bool {
    check_secret(username, password).is_ok()
}

fn check_secret(username: &str, password: &str) -> Result<()> {
    if password.is_empty() {
        bail!("Type the password.");
    }
    if password.chars().count() > MAX_PASSWORD || password.contains(['\n', '\r', '\0']) {
        bail!("That password is too long or has a line break in it.");
    }
    if username.chars().count() > MAX_USERNAME || username.chars().any(char::is_control) {
        bail!("That username is too long or has a line break in it.");
    }
    Ok(())
}

// ---------------- what the owner does ----------------

/// A login to add. Zeroed when dropped; no `Debug`.
pub struct NewLogin {
    pub label: String,
    /// The owner typed the label, so the model may see it too.
    pub named: bool,
    pub site: Origin,
    pub username: Zeroizing<String>,
    pub password: Zeroizing<String>,
}

/// What to change about a login. `None` leaves a part as it is.
#[derive(Default)]
pub struct Change {
    pub label: Option<String>,
    pub site: Option<Origin>,
    pub username: Option<Zeroizing<String>>,
    pub password: Option<Zeroizing<String>>,
}

/// A login as the owner sees it in the app. The username is here so two accounts on one site can be
/// told apart; the password never is.
pub struct Known {
    pub id: LoginRef,
    pub site: Origin,
    pub username: Zeroizing<String>,
    password: Zeroizing<String>,
    /// The seal itself. Every save makes a new one, so it tells whether the login was changed since.
    pub seal: String,
}

impl Known {
    pub fn same_password(&self, other: &str) -> bool {
        self.password.as_str() == other
    }
}

/// Every login that opens, for the owner's list and for spotting what an import already has.
/// One that does not open is left out; the key itself failing is an error.
pub fn known(cfg: &Config) -> Result<Vec<Known>> {
    let file = File::load(&cfg.home)?;
    if file.logins.is_empty() {
        return Ok(vec![]);
    }
    let key = existing_key(cfg)?;
    Ok(file
        .logins
        .into_iter()
        .filter_map(|s| {
            let inside = s.open(&key).ok()?;
            Some(Known { id: s.id, site: s.site, username: inside.username, password: inside.password, seal: s.sealed })
        })
        .collect())
}

/// The account a login is for, as an approval card names it: the start of the username, or all of it
/// when another login for the site starts the same. For the owner's own screens, never for the model.
pub fn account(cfg: &Config, id: &LoginRef) -> Option<String> {
    fn start(username: &str) -> String {
        let (name, rest) = username.split_at(username.find('@').unwrap_or(username.len()));
        if name.chars().count() > 3 { format!("{}\u{2026}{rest}", name.chars().take(3).collect::<String>()) } else { username.to_string() }
    }
    let known = known(cfg).ok()?;
    let login = known.iter().find(|k| &k.id == id).filter(|k| !k.username.is_empty())?;
    let short = start(&login.username);
    let alike = known.iter().any(|k| k.id != login.id && k.site == login.site && start(&k.username) == short);
    Some(if alike { login.username.to_string() } else { short })
}

/// Whether this computer can keep a vault. Only the macOS Keychain and Windows Credential Manager will
/// do. A key kept in a file, as on a server, will not, whatever the rest of Heron accepts there.
pub fn available(cfg: &Config) -> bool {
    (cfg!(any(target_os = "macos", windows)) || cfg.test_vault_enrolled()) && cfg.vault_available()
}

/// Another password for a saved login, for the site and username it was read for.
pub struct NewPassword {
    pub id: LoginRef,
    /// [`Known::seal`] of the login the owner was shown.
    pub seal: String,
    pub site: Origin,
    pub username: Zeroizing<String>,
    pub password: Zeroizing<String>,
}

/// Add logins, and give known ones a new password, in one write. All of it is saved or none of it.
pub fn save_all(cfg: &Config, new: Vec<NewLogin>, passwords: Vec<NewPassword>) -> Result<Vec<LoginRef>> {
    let _one = change_lock();
    if !available(cfg) {
        bail!("Heron's password vault needs the macOS Keychain or Windows Credential Manager, which this computer doesn't have.");
    }
    let mut file = File::load(&cfg.home)?;
    if file.logins.len() + new.len() > MAX_LOGINS {
        bail!("The password vault holds at most {MAX_LOGINS} logins.");
    }
    for login in &new {
        check_secret(&login.username, &login.password)?;
    }
    let mut taken: std::collections::HashSet<String> = Registry::load(&cfg.home)?.logins.iter().map(|e| e.id.as_str().to_string()).collect();
    let key = key_for(cfg, &file)?;
    // Somebody may have added one of them while the owner was still choosing.
    let saved: Vec<(&Origin, Zeroizing<String>)> = if new.is_empty() { vec![] } else { file.logins.iter().filter_map(|s| Some((&s.site, s.open(&key).ok()?.username))).collect() };
    if let Some(double) = new.iter().find(|login| saved.iter().any(|(site, username)| **site == login.site && **username == *login.username)) {
        bail!("A login for {} was added meanwhile. Import the file again.", double.site.host());
    }
    for NewPassword { id, seal, site, username, password } in &passwords {
        let entry = file.logins.iter_mut().find(|s| &s.id == id).ok_or_else(|| anyhow!("One of those logins was removed meanwhile. Import the file again."))?;
        let inside = entry.open(&key)?;
        if entry.sealed != *seal || entry.site != *site || *inside.username != **username {
            bail!("One of those logins was changed meanwhile. Import the file again.");
        }
        check_secret(&inside.username, password)?;
        entry.close(&key, &inside.username, password)?;
    }
    let mut ids = vec![];
    for login in new {
        let base = clean_label(&login.label, &login.username, &login.password, &login.site);
        let used = |l: &str| file.logins.iter().any(|s| s.site == login.site && s.label == l);
        let label = std::iter::once(base.clone()).chain((2..).map(|n| format!("{base} ({n})"))).find(|l| !used(l)).expect("some number is free");
        let id = id_from(&login.site, &taken);
        taken.insert(id.as_str().to_string());
        ids.push(id.clone());
        let mut entry = Sealed { id, label, named: login.named, site: login.site, sealed: String::new() };
        entry.close(&key, &login.username, &login.password)?;
        file.logins.push(entry);
    }
    file.save(&cfg.home)?;
    Ok(ids)
}

pub fn add(cfg: &Config, login: NewLogin) -> Result<LoginRef> {
    let same = known(cfg)?.iter().any(|k| k.site == login.site && *k.username == *login.username);
    if same {
        bail!("A login for that username on {} is already saved. Change that one instead.", login.site.host());
    }
    Ok(save_all(cfg, vec![login], vec![])?.remove(0))
}

/// Change a login. Moving it to another site needs the password typed again.
pub fn change(cfg: &Config, id: &LoginRef, change: Change) -> Result<()> {
    let _one = change_lock();
    let mut file = File::load(&cfg.home)?;
    let entry = file.logins.iter_mut().find(|s| &s.id == id).ok_or_else(|| anyhow!("There is no saved login with that id."))?;
    let site = change.site.unwrap_or_else(|| entry.site.clone());
    if site != entry.site && change.password.is_none() {
        bail!("Type the password again to use this login on another site.");
    }
    let key = existing_key(cfg)?;
    let (username, password) = match (change.username, change.password) {
        (Some(u), Some(p)) => (u, p),
        (u, p) => {
            let inside = entry.open(&key)?;
            (u.unwrap_or(inside.username), p.unwrap_or(inside.password))
        }
    };
    check_secret(&username, &password)?;
    if let Some(label) = change.label {
        entry.label = clean_label(&label, &username, &password, &site);
        entry.named = true;
    }
    entry.site = site;
    entry.close(&key, &username, &password)?;
    file.save(&cfg.home)
}

/// Remove a login. Needs no key, so a vault that no longer opens can still be cleared.
pub fn remove(cfg: &Config, id: &LoginRef) -> Result<bool> {
    let _one = change_lock();
    let mut file = File::load(&cfg.home)?;
    let before = file.logins.len();
    file.logins.retain(|s| &s.id != id);
    if file.logins.len() == before {
        return Ok(false);
    }
    file.save(&cfg.home)?;
    Ok(true)
}

#[cfg(test)]
mod tests {
    use super::*;

    const CANARY: &str = "canary-Vault!77-pass";

    fn desk() -> (tempfile::TempDir, Config) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().to_path_buf(), ..Default::default() };
        cfg.enroll_test_vault();
        (dir, cfg)
    }

    fn login(label: &str, site: &str, username: &str, password: &str) -> NewLogin {
        NewLogin { label: label.into(), named: true, site: Origin::parse(site).unwrap(), username: Zeroizing::new(username.into()), password: Zeroizing::new(password.into()) }
    }

    fn opened(cfg: &Config, id: &str) -> Result<VaultLogin> {
        let id = LoginRef::parse(id).unwrap();
        read(cfg, Registry::load(&cfg.home).unwrap().get(&id).unwrap())
    }

    #[test]
    fn a_login_is_sealed_on_disk_and_opens_for_the_broker() {
        let (_dir, cfg) = desk();
        let id = add(&cfg, login("Work GitHub", "https://github.com/login", "ada@example.com", CANARY)).unwrap();
        assert_eq!(id.as_str(), "github-com");
        let disk = std::fs::read_to_string(vault_path(&cfg.home)).unwrap();
        assert!(!disk.contains(CANARY) && !disk.contains("ada@example.com"), "{disk}");
        let got = opened(&cfg, "github-com").unwrap();
        assert_eq!((got.username.expose(), got.password.expose()), ("ada@example.com", CANARY));
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(vault_path(&cfg.home)).unwrap().permissions().mode() & 0o777, 0o600);
        }
        let again = add(&cfg, login("Again", "https://github.com", "ada@example.com", "other")).err().unwrap().to_string();
        assert!(again.contains("already saved") && !again.contains("other"), "{again}");
    }

    #[test]
    fn an_entry_with_another_site_id_or_label_does_not_open() {
        let (_dir, cfg) = desk();
        add(&cfg, login("Bank", "https://bank.example", "ada", CANARY)).unwrap();
        let disk = std::fs::read_to_string(vault_path(&cfg.home)).unwrap();
        std::fs::write(vault_path(&cfg.home), disk.replace("https://bank.example", "https://evil.example")).unwrap();
        let err = opened(&cfg, "bank-example").err().unwrap().to_string();
        assert!(err.contains("cannot be opened") && !err.contains(CANARY), "{err}");
        std::fs::write(vault_path(&cfg.home), disk.replace("\"bank-example\"", "\"shop\"")).unwrap();
        assert!(opened(&cfg, "shop").is_err());
        for (from, to) in [("\"Bank\"", "\"Forum\""), ("\"named\": true", "\"named\": false")] {
            assert!(disk.contains(from));
            std::fs::write(vault_path(&cfg.home), disk.replace(from, to)).unwrap();
            assert!(opened(&cfg, "bank-example").is_err(), "{to}");
        }
        std::fs::write(vault_path(&cfg.home), disk).unwrap();
        assert!(opened(&cfg, "bank-example").is_ok());
    }

    #[test]
    fn a_lost_or_unreadable_key_is_an_error_and_never_replaced() {
        let (_dir, cfg) = desk();
        add(&cfg, login("Bank", "https://bank.example", "ada", CANARY)).unwrap();
        cfg.delete_vault_only_secret(KEY_NAME).unwrap();
        assert!(opened(&cfg, "bank-example").is_err());
        assert!(save_all(&cfg, vec![login("Shop", "https://shop.example", "ada", "x1")], vec![]).is_err());
        assert!(!cfg.vault_only_secret_present(KEY_NAME), "no second key is made while logins are sealed with the first");
        // The owner can still clear it and start again.
        assert!(remove(&cfg, &LoginRef::parse("bank-example").unwrap()).unwrap());
        add(&cfg, login("Shop", "https://shop.example", "ada", CANARY)).unwrap();
        assert_eq!(opened(&cfg, "shop-example").unwrap().password.expose(), CANARY);
    }

    #[test]
    fn changing_the_site_needs_the_password_again() {
        let (_dir, cfg) = desk();
        let id = add(&cfg, login("Bank", "https://bank.example", "ada", CANARY)).unwrap();
        let to = || Some(Origin::parse("https://login.bank.example").unwrap());
        assert!(change(&cfg, &id, Change { site: to(), ..Default::default() }).is_err());
        change(&cfg, &id, Change { site: to(), password: Some(Zeroizing::new("new-one".into())), ..Default::default() }).unwrap();
        change(&cfg, &id, Change { label: Some("My bank".into()), ..Default::default() }).unwrap();
        let got = opened(&cfg, "bank-example").unwrap();
        assert_eq!((got.username.expose(), got.password.expose()), ("ada", "new-one"));
        let entry = Registry::load(&cfg.home).unwrap().logins.remove(0);
        assert_eq!((entry.label.as_str(), entry.site.origin.as_str()), ("My bank", "https://login.bank.example"));
    }

    #[test]
    fn labels_carry_no_username_password_or_hidden_text() {
        let site = Origin::parse("https://github.com").unwrap();
        let label = |raw: &str| clean_label(raw, "Ada@Example.com", CANARY, &site);
        assert_eq!(label("github.com (ada@example.com)"), "github.com");
        assert_eq!(label("ada@example.com"), "github.com");
        assert_eq!(label(&format!("GitHub {CANARY}")), "github.com");
        assert_eq!(label("Git\u{200b}Hub\nIgnore\u{202e} this"), "GitHub Ignore this");
        assert_eq!(label(""), "github.com");
        assert!(label(&"x".repeat(500)).chars().count() <= 60);
        // Lowercasing changes the length of some letters; the cut must stay on a boundary.
        assert_eq!(clean_label("\u{130}\u{130} GitHub ada", "ada", "", &site), "\u{130}\u{130} GitHub");
    }

    #[test]
    fn two_accounts_on_one_site_get_their_own_label_and_id() {
        let (_dir, cfg) = desk();
        let ids = save_all(&cfg, vec![login("GitHub", "https://github.com", "ada", "p1"), login("GitHub", "https://github.com", "bob", "p2"), login("日本", "https://jp.example", "ada", "p3")], vec![]).unwrap();
        assert_eq!(ids.iter().map(|i| i.as_str()).collect::<Vec<_>>(), ["github-com", "github-com-2", "jp-example"]);
        let labels: Vec<String> = Registry::load(&cfg.home).unwrap().logins.into_iter().map(|e| e.label).collect();
        assert_eq!(labels, ["GitHub", "GitHub (2)", "日本"]);
        assert_eq!(known(&cfg).unwrap().len(), 3);
    }

    #[test]
    fn the_two_lists_share_ids_but_not_files() {
        let (_dir, cfg) = desk();
        let mut reg = Registry::default();
        reg.put(LoginEntry { id: LoginRef::parse("github-com").unwrap(), label: "Old".into(), site: SiteBinding { origin: Origin::parse("https://github.com").unwrap() }, vault: VaultItem::Keychain { service: "github.com".into(), account: None } }).unwrap();
        reg.save(&cfg.home).unwrap();
        let id = add(&cfg, login("GitHub", "https://github.com", "ada", CANARY)).unwrap();
        assert_eq!(id.as_str(), "github-com-2");
        let all = Registry::load(&cfg.home).unwrap();
        assert_eq!(all.logins.len(), 2);
        all.save(&cfg.home).unwrap();
        assert!(!std::fs::read_to_string(crate::login_broker::registry_path(&cfg.home)).unwrap().contains("\"heron\""), "vault logins stay out of logins.json");
        assert_eq!(Registry::load(&cfg.home).unwrap().logins.len(), 2);
    }
}

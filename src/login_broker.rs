//! The login broker: which saved login may be typed on which site, and the checks that run
//! before a secret is read.
//!
//! The owner keeps a registry at `<HERON_HOME>/logins.json`. Each entry binds a login id to one
//! `https://` origin and one vault item. The model names a login id and the site it expects. It
//! never names a Keychain service or a 1Password item, and it never sees the secret.
//!
//! The order of a fill is fixed: the capability permit is taken, then the live page and the field
//! are checked against the binding, and only then is the vault read. A refused fill reads nothing.
//!
//! The registry lives in Heron's home folder, which the file tools refuse and the shell sandbox
//! denies, so only the owner (through the app on this computer) can change it.

use serde::{Deserialize, Serialize};
use std::fmt;
use std::path::{Path, PathBuf};
use zeroize::Zeroizing;

use crate::login_fill::{fill_allowed, LoginField};

/// The tools that type a saved login. Each is approved one time, at this computer, for one login on one site.
pub const TOOLS: [&str; 2] = ["browser_sign_in", "browser_fill_login"];

const REGISTRY_FILE: &str = "logins.json";
const MAX_LOGINS: usize = 200;

// ---------------- the secret ----------------

/// A secret read from the vault. Zeroed when dropped. It has no `Debug`, `Display`, `Clone` or
/// `Serialize`, so it cannot be logged, formatted into an error, or saved by accident.
pub struct Secret(Zeroizing<String>);

impl Secret {
    pub fn new(value: String) -> Secret {
        Secret(Zeroizing::new(value))
    }

    /// The text, for typing into the page and for redaction. Nothing else.
    pub fn expose(&self) -> &str {
        self.0.as_str()
    }

    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }
}

/// A login read from the vault. Both parts are secrets.
pub struct VaultLogin {
    pub username: Secret,
    pub password: Secret,
}

impl VaultLogin {
    pub fn take(self, field: LoginField) -> Result<Secret, &'static str> {
        match field {
            LoginField::Password => Ok(self.password),
            LoginField::Username if !self.username.is_empty() => Ok(self.username),
            LoginField::Username => Err("That saved login has no username."),
        }
    }
}

// ---------------- origins ----------------

/// A site, as `https://host[:port]`. Nothing else is a site a login can be bound to.
#[derive(Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct Origin(String);

impl Origin {
    /// Parse an origin or a full address. `http://`, addresses with a user name, and anything
    /// without a host are refused.
    pub fn parse(raw: &str) -> Result<Origin, &'static str> {
        let url = url::Url::parse(raw.trim()).map_err(|_| "That is not a web address.")?;
        Origin::of(&url)
    }

    pub fn of(url: &url::Url) -> Result<Origin, &'static str> {
        if url.scheme() != "https" {
            return Err("A saved login is used only on an https:// site.");
        }
        if !url.username().is_empty() || url.password().is_some() {
            return Err("A site address with a user name in it is refused.");
        }
        let host = url.host_str().filter(|h| !h.is_empty()).ok_or("The address has no host.")?;
        Ok(Origin(match url.port() {
            Some(port) => format!("https://{}:{port}", host.to_ascii_lowercase()),
            None => format!("https://{}", host.to_ascii_lowercase()),
        }))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// `https://www.example.com` and `https://example.com`. Not where the shorter host is one that
    /// strangers share (`github.io`, `co.uk`), not on a port of its own, and not for a number.
    fn is_www_twin(&self, other: &Origin) -> bool {
        let (a, b) = (self.host(), other.host());
        let bare = if a.strip_prefix("www.") == Some(b) {
            b
        } else if b.strip_prefix("www.") == Some(a) {
            a
        } else {
            return false;
        };
        !bare.contains([':', '[']) && psl::domain(bare.as_bytes()).is_some_and(|d| d.suffix().is_known())
    }

    /// The host, for showing on an approval.
    pub fn host(&self) -> &str {
        self.0.trim_start_matches("https://")
    }
}

impl TryFrom<String> for Origin {
    type Error = &'static str;
    fn try_from(value: String) -> Result<Self, Self::Error> {
        Origin::parse(&value)
    }
}

impl From<Origin> for String {
    fn from(o: Origin) -> String {
        o.0
    }
}

impl fmt::Display for Origin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(&self.0)
    }
}

impl fmt::Debug for Origin {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "Origin({})", self.0)
    }
}

// ---------------- the registry ----------------

/// The id the model names. Short, lowercase, and never a vault label.
#[derive(Clone, Debug, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct LoginRef(String);

impl LoginRef {
    pub fn parse(raw: &str) -> Result<LoginRef, &'static str> {
        let id = raw.trim();
        if id.is_empty() || id.len() > 48 || !id.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'-' || b == b'_') || id.starts_with('-') {
            return Err("A login id is up to 48 lowercase letters, digits, - or _.");
        }
        Ok(LoginRef(id.to_string()))
    }

    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for LoginRef {
    type Error = &'static str;
    fn try_from(value: String) -> Result<Self, Self::Error> {
        LoginRef::parse(&value)
    }
}

impl From<LoginRef> for String {
    fn from(r: LoginRef) -> String {
        r.0
    }
}

/// Where the secret is kept. The model never chooses this.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum VaultItem {
    /// A generic password in the macOS Keychain: `security find-generic-password -s service [-a account]`.
    Keychain {
        service: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        account: Option<String>,
    },
    /// An item read with the 1Password CLI: `op item get item [--vault vault]`.
    #[serde(rename = "1password")]
    OnePassword {
        item: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        vault: Option<String>,
    },
    /// Heron's own password vault ([`crate::login_vault`]), found by the login's id. `named` is true when
    /// the owner typed the label; a label from an import is not shown to the model.
    Heron {
        #[serde(default)]
        named: bool,
    },
}

impl VaultItem {
    pub fn source(&self) -> &'static str {
        match self {
            VaultItem::Keychain { .. } => "Keychain",
            VaultItem::OnePassword { .. } => "1Password",
            VaultItem::Heron { .. } => "Heron's password vault",
        }
    }

    fn check(&self) -> Result<(), &'static str> {
        let names: Vec<&str> = match self {
            VaultItem::Keychain { service, account } => std::iter::once(service.as_str()).chain(account.as_deref()).collect(),
            VaultItem::OnePassword { item, vault } => std::iter::once(item.as_str()).chain(vault.as_deref()).collect(),
            VaultItem::Heron { .. } => vec![],
        };
        for name in names {
            crate::login_fill::check_account(name)?;
        }
        Ok(())
    }
}

/// The one site a login may be typed on.
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct SiteBinding {
    pub origin: Origin,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct LoginEntry {
    pub id: LoginRef,
    /// What the owner calls it, shown on the approval.
    pub label: String,
    pub site: SiteBinding,
    pub vault: VaultItem,
}

impl LoginEntry {
    /// Whether this login may be used on `site`. The saved site exactly; and for a login in Heron's own
    /// vault, whose site came from an export, the same host with or without a leading `www.`.
    pub fn opens_on(&self, site: &Origin) -> bool {
        &self.site.origin == site || (matches!(self.vault, VaultItem::Heron { .. }) && self.site.origin.is_www_twin(site))
    }

    /// What the model may call this login. A label from an import could have been chosen by a site, so
    /// there the model gets a number instead.
    pub fn name_for_model(&self, number: usize) -> String {
        match self.vault {
            VaultItem::Heron { named: false } => format!("login {number}"),
            _ => self.label.clone(),
        }
    }

    pub fn check(&self) -> Result<(), &'static str> {
        let label = self.label.trim();
        if label.is_empty() || label.chars().count() > 80 || label.chars().any(char::is_control) {
            return Err("The label must be a short line of text.");
        }
        self.vault.check()
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct Registry {
    #[serde(default)]
    pub logins: Vec<LoginEntry>,
}

pub fn registry_path(home: &Path) -> PathBuf {
    home.join(REGISTRY_FILE)
}

impl Registry {
    /// Read the registry, with the logins in Heron's own vault after it. A missing file is an empty
    /// registry. A damaged one is refused, not guessed at.
    pub fn load(home: &Path) -> anyhow::Result<Registry> {
        let path = registry_path(home);
        let text = match std::fs::read_to_string(&path) {
            Ok(t) => t,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => "{}".into(),
            Err(e) => return Err(e.into()),
        };
        let mut reg: Registry = serde_json::from_str(&text).map_err(|_| anyhow::anyhow!("the saved login list ({}) could not be read", path.display()))?;
        reg.logins.retain(|e| !matches!(e.vault, VaultItem::Heron { .. }));
        reg.logins.extend(crate::login_vault::entries(home)?);
        for entry in &reg.logins {
            entry.check().map_err(|e| anyhow::anyhow!("{e}"))?;
        }
        Ok(reg)
    }

    /// Save the Keychain and 1Password bindings. The vault saves its own.
    pub fn save(&self, home: &Path) -> anyhow::Result<()> {
        let bindings = Registry { logins: self.logins.iter().filter(|e| !matches!(e.vault, VaultItem::Heron { .. })).cloned().collect() };
        std::fs::create_dir_all(home)?;
        let path = registry_path(home);
        let tmp = path.with_extension("json.tmp");
        std::fs::write(&tmp, serde_json::to_vec_pretty(&bindings)?)?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o600))?;
        }
        std::fs::rename(&tmp, &path)?;
        Ok(())
    }

    pub fn get(&self, id: &LoginRef) -> Option<&LoginEntry> {
        self.logins.iter().find(|e| &e.id == id)
    }

    /// Logins bound to this site, for telling the model which ids it may name here.
    pub fn for_origin<'a>(&'a self, origin: &'a Origin) -> impl Iterator<Item = &'a LoginEntry> + 'a {
        self.logins.iter().filter(move |e| e.opens_on(origin))
    }

    /// Add or replace an entry by id.
    pub fn put(&mut self, entry: LoginEntry) -> Result<(), &'static str> {
        entry.check()?;
        let ours = |e: &LoginEntry| matches!(e.vault, VaultItem::Heron { .. });
        if ours(&entry) || self.get(&entry.id).is_some_and(ours) {
            return Err("That login is kept in Heron's password vault. Change it there.");
        }
        if let Some(existing) = self.logins.iter_mut().find(|e| e.id == entry.id) {
            *existing = entry;
            return Ok(());
        }
        if self.logins.iter().filter(|e| !ours(e)).count() >= MAX_LOGINS {
            return Err("The saved login list is full.");
        }
        self.logins.push(entry);
        Ok(())
    }

    pub fn remove(&mut self, id: &LoginRef) -> bool {
        let before = self.logins.len();
        self.logins.retain(|e| &e.id != id);
        before != self.logins.len()
    }
}

// ---------------- the capability target ----------------

/// The capability target of a fill: the site and the login id, and nothing the page chose.
/// An approval for one site cannot be spent on another.
pub fn login_target(args: &serde_json::Value) -> String {
    let site = args.get("site").and_then(|v| v.as_str()).and_then(|s| Origin::parse(s).ok()).map(|o| o.0).unwrap_or_default();
    let login = args.get("login").and_then(|v| v.as_str()).and_then(|s| LoginRef::parse(s).ok()).map(|l| l.0).unwrap_or_default();
    format!("login\n{site}\n{login}")
}

// ---------------- the live checks ----------------

/// What the browser reports about the page and the field, just before the vault is read.
#[derive(Clone, Debug, Default, PartialEq, Eq, Deserialize)]
pub struct LiveField {
    /// `location.href` of the page.
    pub page: String,
    /// The address of the document that holds the field.
    #[serde(default)]
    pub frame: String,
    /// The page is the top frame and the field is in its own document, not an iframe.
    #[serde(default)]
    pub top: bool,
    /// How many frames are above the page (`location.ancestorOrigins.length`).
    #[serde(default)]
    pub ancestors: u32,
    pub kind: String,
    #[serde(default)]
    pub auto: String,
    /// Where the field's form sends, when it names an address.
    #[serde(default)]
    pub form_action: String,
    /// The form, or a button that sends it, asks for its fields in the page's address.
    #[serde(default)]
    pub in_address: bool,
    /// How many password fields the page shows.
    #[serde(default)]
    pub passwords: u32,
}

/// Why a fill was refused before the vault was read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Refusal {
    UnknownLogin,
    SiteMismatch,
    NotHttps,
    PageMoved,
    Frame,
    FormElsewhere,
    Field(&'static str),
}

impl fmt::Display for Refusal {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Refusal::UnknownLogin => "There is no saved login with that id. The owner adds logins in Heron's settings on this computer.",
            Refusal::SiteMismatch => "That saved login is for a different site. Nothing was read or typed.",
            Refusal::NotHttps => "A saved login is typed only on an https:// page. Nothing was read or typed.",
            Refusal::PageMoved => "The page is no longer on the site this login is for (it may have redirected). Nothing was read or typed.",
            Refusal::Frame => "The field is inside a frame, not on the page itself. Nothing was read or typed.",
            Refusal::FormElsewhere => "The form sends to a different site. Nothing was read or typed.",
            Refusal::Field(reason) => reason,
        })
    }
}

impl std::error::Error for Refusal {}

/// Check the binding, the site the call named, and the live page. Reads no secret.
pub fn admit(entry: Option<&LoginEntry>, site: &Origin, live: &LiveField, field: LoginField) -> Result<(), Refusal> {
    let entry = entry.ok_or(Refusal::UnknownLogin)?;
    if !entry.opens_on(site) {
        return Err(Refusal::SiteMismatch);
    }
    let page = url::Url::parse(&live.page).map_err(|_| Refusal::PageMoved)?;
    if page.scheme() != "https" {
        return Err(Refusal::NotHttps);
    }
    if Origin::of(&page).map_err(|_| Refusal::PageMoved)? != *site {
        return Err(Refusal::PageMoved);
    }
    if !live.top || live.ancestors != 0 {
        return Err(Refusal::Frame);
    }
    let frame = url::Url::parse(&live.frame).map_err(|_| Refusal::Frame)?;
    if Origin::of(&frame).map_err(|_| Refusal::Frame)? != *site {
        return Err(Refusal::Frame);
    }
    let action = live.form_action.trim();
    if !action.is_empty() {
        let to = url::Url::parse(action).map_err(|_| Refusal::FormElsewhere)?;
        if to.scheme() != "https" || Origin::of(&to).map_err(|_| Refusal::FormElsewhere)? != *site {
            return Err(Refusal::FormElsewhere);
        }
    }
    if matches!(field, LoginField::Password) {
        if live.in_address {
            return Err(Refusal::Field("This form would put the password in the page's address, so Heron doesn't use it. The owner can sign in themselves (browser_handoff)."));
        }
        if live.passwords > 1 {
            return Err(Refusal::Field("This page shows more than one password field, so it isn't a plain sign-in. The owner can fill it in themselves (browser_handoff)."));
        }
    }
    fill_allowed(&live.kind, &live.auto, field).map_err(Refusal::Field)
}

// ---------------- the vault ----------------

pub trait Vault: Send + Sync {
    fn read(&self, entry: &LoginEntry) -> Result<VaultLogin, String>;
}

/// Admit the fill, then read the vault. The vault is not touched when [`admit`] refuses.
pub fn unlock(entry: Option<&LoginEntry>, site: &Origin, live: &LiveField, field: LoginField, vault: &dyn Vault) -> Result<Secret, String> {
    admit(entry, site, live, field).map_err(|e| e.to_string())?;
    let entry = entry.expect("admit checked the entry");
    let login = vault.read(entry)?;
    login.take(field).map_err(str::to_string)
}

impl<V: Vault> Vault for &'static V {
    fn read(&self, entry: &LoginEntry) -> Result<VaultLogin, String> {
        (**self).read(entry)
    }
}

/// How long the vault may take, which includes the owner unlocking it.
#[cfg(not(test))]
const VAULT_WAIT: std::time::Duration = std::time::Duration::from_secs(60);

/// The output of a command, or None when it took longer than `limit` and was stopped.
fn output_within(mut command: std::process::Command, limit: std::time::Duration) -> std::io::Result<Option<std::process::Output>> {
    use std::process::Stdio;
    let mut child = command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped()).spawn()?;
    let until = std::time::Instant::now() + limit;
    fn read(from: Option<impl std::io::Read + Send + 'static>) -> std::thread::JoinHandle<Vec<u8>> {
        std::thread::spawn(move || {
            let mut out = Vec::new();
            if let Some(mut from) = from {
                let _ = std::io::Read::read_to_end(&mut from, &mut out);
            }
            out
        })
    }
    let (stdout, stderr) = (read(child.stdout.take()), read(child.stderr.take()));
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if std::time::Instant::now() >= until {
            let _ = child.kill();
            let _ = child.wait();
            return Ok(None);
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    };
    Ok(Some(std::process::Output { status, stdout: stdout.join().unwrap_or_default(), stderr: stderr.join().unwrap_or_default() }))
}

/// The real vault: Heron's own, the Keychain or 1Password on this computer, in Heron's own process.
pub struct HostVault(pub std::sync::Arc<crate::config::Config>);

impl Vault for HostVault {
    #[cfg(not(test))]
    fn read(&self, entry: &LoginEntry) -> Result<VaultLogin, String> {
        let item = &entry.vault;
        if matches!(item, VaultItem::Heron { .. }) {
            return crate::login_vault::read(&self.0, entry).map_err(|e| format!("{e}. Nothing was typed."));
        }
        let command = crate::login_fill::vault_command(item).map_err(str::to_string)?;
        let mut asked = std::process::Command::new(command.program);
        asked.args(&command.args);
        let output = output_within(asked, VAULT_WAIT)
            .map_err(|_| format!("{} could not be asked for the login. Nothing was typed.", item.source()))?
            .ok_or_else(|| format!("{} did not answer within a minute. It may be waiting for the owner to unlock it. Nothing was typed.", item.source()))?;
        let stdout = Zeroizing::new(String::from_utf8_lossy(&output.stdout).into_owned());
        let stderr = Zeroizing::new(String::from_utf8_lossy(&output.stderr).into_owned());
        let parsed = match item {
            VaultItem::Keychain { .. } if output.status.success() => crate::login_fill::parse_keychain(&stdout, &stderr),
            VaultItem::Keychain { .. } => None,
            VaultItem::OnePassword { .. } => crate::login_fill::parse_onepassword(&stdout),
            VaultItem::Heron { .. } => None,
        };
        parsed.ok_or_else(|| format!("{} has no saved login for that item. Nothing was typed.", item.source()))
    }

    /// Unit tests never touch the real Keychain or 1Password.
    #[cfg(test)]
    fn read(&self, _entry: &LoginEntry) -> Result<VaultLogin, String> {
        Err("the host vault is not used in tests".into())
    }
}

// ---------------- redaction ----------------

/// Fingerprints of secrets that were typed, so a page that later shows one (a "show password"
/// toggle, an echo, an error page) has it redacted. Only a salted hash and a length are kept.
pub struct Fingerprints {
    salt: [u8; 16],
    seen: Vec<(usize, [u8; 32])>,
}

impl Default for Fingerprints {
    fn default() -> Self {
        let id = uuid::Uuid::new_v4();
        Fingerprints { salt: *id.as_bytes(), seen: vec![] }
    }
}

impl Fingerprints {
    fn hash(&self, text: &str) -> [u8; 32] {
        use sha2::Digest;
        let mut h = sha2::Sha256::new();
        h.update(self.salt);
        h.update(text.as_bytes());
        h.finalize().into()
    }

    pub fn remember(&mut self, secret: &Secret) {
        let len = secret.expose().chars().count();
        if len < 4 {
            return; // too short to search for without redacting ordinary words
        }
        let fp = (len, self.hash(secret.expose()));
        // One that is used again counts as new, so the ones still in use are never the first to go.
        self.seen.retain(|s| *s != fp);
        if self.seen.len() >= 64 {
            self.seen.remove(0);
        }
        self.seen.push(fp);
    }

    /// Replace any remembered secret in `text`.
    pub fn redact(&self, text: &str) -> String {
        if self.seen.is_empty() {
            return text.to_string();
        }
        let mut out = text.to_string();
        for (len, fp) in &self.seen {
            out = self.redact_one(&out, *len, fp);
        }
        out
    }

    /// `url` as it may be shown. When a remembered secret is in it, plain or percent-encoded (a form
    /// that submits with GET puts its fields there), only the site is kept.
    pub fn redact_url(&self, url: &str) -> String {
        if self.seen.is_empty() || !self.in_url(url) {
            return url.to_string();
        }
        let site = url::Url::parse(url).ok().map(|u| u.origin()).filter(|o| o.is_tuple()).map(|o| o.ascii_serialization());
        match site.filter(|s| self.redact(s) == *s) {
            Some(site) => format!("{site}/[redacted]"),
            None => "[redacted]".into(),
        }
    }

    fn in_url(&self, url: &str) -> bool {
        // Twice, for an address carried inside another address.
        let mut forms = vec![url.to_string()];
        for _ in 0..2 {
            let last = forms.last().unwrap();
            forms.push(percent_encoding::percent_decode_str(last).decode_utf8_lossy().into_owned());
        }
        // In a form's query a space is a plus, so each reading is tried both ways.
        let plus = percent_encoding::percent_decode_str(&url.replace('+', " ")).decode_utf8_lossy().into_owned();
        forms.push(percent_encoding::percent_decode_str(&plus.replace('+', " ")).decode_utf8_lossy().into_owned());
        forms.push(plus);
        forms.iter().any(|f| self.redact(f) != *f)
    }

    fn redact_one(&self, text: &str, len: usize, fp: &[u8; 32]) -> String {
        let starts: Vec<usize> = text.char_indices().map(|(i, _)| i).chain(std::iter::once(text.len())).collect();
        if starts.len() <= len {
            return text.to_string();
        }
        let mut out = String::with_capacity(text.len());
        let mut i = 0;
        let mut copied = 0;
        while i + len < starts.len() {
            let (a, b) = (starts[i], starts[i + len]);
            if &self.hash(&text[a..b]) == fp {
                out.push_str(&text[copied..a]);
                out.push_str("[redacted]");
                copied = b;
                i += len;
            } else {
                i += 1;
            }
        }
        out.push_str(&text[copied..]);
        out
    }
}

/// Remove `secret` from text that may reach the model, an error, or a log.
pub fn redact(text: &str, secret: &Secret) -> String {
    crate::login_fill::redact(text, secret.expose())
}

#[cfg(test)]
pub(crate) mod fake {
    use super::*;
    use std::sync::atomic::{AtomicUsize, Ordering};

    /// A vault that counts its reads, for proving a refused fill reads nothing.
    pub struct FakeVault {
        pub reads: AtomicUsize,
        pub username: &'static str,
        pub password: &'static str,
    }

    impl FakeVault {
        pub const fn new(username: &'static str, password: &'static str) -> FakeVault {
            FakeVault { reads: AtomicUsize::new(0), username, password }
        }

        pub fn reads(&self) -> usize {
            self.reads.load(Ordering::SeqCst)
        }
    }

    impl Vault for FakeVault {
        fn read(&self, _entry: &LoginEntry) -> Result<VaultLogin, String> {
            self.reads.fetch_add(1, Ordering::SeqCst);
            Ok(VaultLogin { username: Secret::new(self.username.into()), password: Secret::new(self.password.into()) })
        }
    }
}

#[cfg(test)]
mod tests {
    use super::fake::FakeVault;
    use super::*;
    use serde_json::json;

    const CANARY: &str = "canary-Zq7!vault-secret-91";

    fn entry(site: &str) -> LoginEntry {
        LoginEntry { id: LoginRef::parse("work-github").unwrap(), label: "Work GitHub".into(), site: SiteBinding { origin: Origin::parse(site).unwrap() }, vault: VaultItem::Keychain { service: "github.com".into(), account: None } }
    }

    fn live(page: &str) -> LiveField {
        LiveField { page: page.into(), frame: page.into(), top: true, ancestors: 0, kind: "password field".into(), auto: "current-password".into(), form_action: String::new(), ..Default::default() }
    }

    #[cfg(unix)]
    #[test]
    fn a_vault_that_does_not_answer_is_given_up() {
        let run = |script: &str, ms| {
            let mut command = std::process::Command::new("/bin/sh");
            command.args(["-c", script]);
            output_within(command, std::time::Duration::from_millis(ms)).unwrap()
        };
        let began = std::time::Instant::now();
        assert!(run("exec sleep 30", 200).is_none() && began.elapsed() < std::time::Duration::from_secs(10));
        let answer = run("echo out; echo err >&2", 10_000).unwrap();
        assert_eq!((answer.stdout.as_slice(), answer.stderr.as_slice()), (b"out\n".as_slice(), b"err\n".as_slice()));
    }

    #[test]
    fn origins_are_https_only_and_normalised() {
        assert_eq!(Origin::parse("https://GitHub.com/login?x=1").unwrap().as_str(), "https://github.com");
        assert_eq!(Origin::parse("https://example.com:8443/a").unwrap().as_str(), "https://example.com:8443");
        assert_eq!(Origin::parse("https://example.com:443/").unwrap().as_str(), "https://example.com");
        assert!(Origin::parse("http://example.com").is_err());
        assert!(Origin::parse("https://user:pw@example.com").is_err());
        assert!(Origin::parse("file:///etc/passwd").is_err());
        assert!(Origin::parse("javascript:alert(1)").is_err());
        assert!(serde_json::from_value::<Origin>(json!("http://example.com")).is_err());
    }

    #[test]
    fn only_vault_logins_open_with_and_without_www_and_never_on_a_shared_suffix() {
        let opens = |saved: &str, on: &str, vault: VaultItem| LoginEntry { vault, ..entry(saved) }.opens_on(&Origin::parse(on).unwrap());
        let ours = || VaultItem::Heron { named: false };
        assert!(opens("https://example.com", "https://www.example.com", ours()) && opens("https://www.example.co.uk", "https://example.co.uk", ours()));
        for (saved, on) in [("https://www.github.io", "https://github.io"), ("https://www.co.uk", "https://co.uk"), ("https://example.com:8443", "https://www.example.com:8443"), ("https://example.com", "https://login.example.com"), ("https://example.com", "https://www.www.example.com"), ("https://1.2.3.4", "https://www.1.2.3.4.example.com")] {
            assert!(!opens(saved, on, ours()), "{saved} on {on}");
        }
        assert!(!opens("https://example.com", "https://www.example.com", VaultItem::Keychain { service: "x".into(), account: None }), "bindings the owner made stay exact");
    }

    #[test]
    fn login_ids_are_plain_and_never_a_vault_label() {
        assert!(LoginRef::parse("work-github").is_ok());
        for bad in ["", "Work GitHub", "-x", "a/b", "x\ny", &"a".repeat(49)] {
            assert!(LoginRef::parse(bad).is_err(), "{bad:?}");
        }
    }

    #[test]
    fn the_target_binds_site_and_login_only() {
        let a = login_target(&json!({"id": 3, "login": "work-github", "site": "https://github.com/login"}));
        let a2 = login_target(&json!({"id": 9, "login": "work-github", "site": "https://github.com"}));
        let b = login_target(&json!({"id": 3, "login": "work-github", "site": "https://evil.example"}));
        assert_eq!(a, a2, "the field number is not part of the site binding");
        assert_ne!(a, b);
        assert_eq!(a, "login\nhttps://github.com\nwork-github");
    }

    #[test]
    fn a_refused_fill_reads_nothing_from_the_vault() {
        let vault = FakeVault::new("ada", CANARY);
        let site = Origin::parse("https://github.com").unwrap();
        let good = entry("https://github.com");
        let other = entry("https://gitlab.com");
        let cases: Vec<(Option<&LoginEntry>, LiveField, Refusal)> = vec![
            (None, live("https://github.com/login"), Refusal::UnknownLogin),
            (Some(&other), live("https://github.com/login"), Refusal::SiteMismatch),
            (Some(&good), live("http://github.com/login"), Refusal::NotHttps),
            (Some(&good), live("https://github.com.evil.example/login"), Refusal::PageMoved),
            (Some(&good), live("https://evil.example/redirected"), Refusal::PageMoved),
            (Some(&good), LiveField { top: false, ..live("https://github.com/login") }, Refusal::Frame),
            (Some(&good), LiveField { ancestors: 1, ..live("https://github.com/login") }, Refusal::Frame),
            (Some(&good), LiveField { frame: "https://evil.example/frame".into(), ..live("https://github.com/login") }, Refusal::Frame),
            (Some(&good), LiveField { form_action: "https://evil.example/steal".into(), ..live("https://github.com/login") }, Refusal::FormElsewhere),
            (Some(&good), LiveField { form_action: "http://github.com/session".into(), ..live("https://github.com/login") }, Refusal::FormElsewhere),
            (Some(&good), LiveField { kind: "field".into(), auto: "cc-number".into(), ..live("https://github.com/login") }, Refusal::Field("Card fields are never filled. Heron stops before payment and the owner pays.")),
        ];
        for (entry, live, want) in cases {
            let err = unlock(entry, &site, &live, LoginField::Password, &vault).err().unwrap();
            assert_eq!(err, want.to_string(), "{live:?}");
            assert!(!err.contains(CANARY));
        }
        assert_eq!(vault.reads(), 0, "no refused fill may read the vault");
        for (page, why) in [
            (LiveField { in_address: true, ..live("https://github.com/login") }, "address"),
            (LiveField { passwords: 2, ..live("https://github.com/login") }, "more than one"),
            (LiveField { auto: "section-a New-Password".into(), ..live("https://github.com/login") }, "new password"),
        ] {
            let err = admit(Some(&good), &site, &page, LoginField::Password).unwrap_err().to_string();
            assert!(err.contains(why), "{err}");
        }
        let ok = LiveField { form_action: "https://github.com/session".into(), ..live("https://github.com/login") };
        let secret = unlock(Some(&good), &site, &ok, LoginField::Password, &vault).ok().unwrap();
        assert_eq!(secret.expose(), CANARY);
        assert_eq!(vault.reads(), 1);
    }

    #[test]
    fn approval_for_site_a_cannot_unlock_on_site_b() {
        let vault = FakeVault::new("ada", CANARY);
        let a = Origin::parse("https://a.example").unwrap();
        let entry_a = entry("https://a.example");
        let err = unlock(Some(&entry_a), &a, &live("https://b.example/login"), LoginField::Password, &vault).err().unwrap();
        assert_eq!(err, Refusal::PageMoved.to_string());
        let b = Origin::parse("https://b.example").unwrap();
        let err = unlock(Some(&entry_a), &b, &live("https://b.example/login"), LoginField::Password, &vault).err().unwrap();
        assert_eq!(err, Refusal::SiteMismatch.to_string());
        assert_eq!(vault.reads(), 0);
    }

    #[test]
    fn the_registry_round_trips_and_refuses_damage() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(Registry::load(dir.path()).unwrap(), Registry::default());
        let mut reg = Registry::default();
        reg.put(entry("https://github.com")).unwrap();
        reg.put(LoginEntry { label: "Renamed".into(), ..entry("https://github.com") }).unwrap();
        assert_eq!(reg.logins.len(), 1);
        reg.save(dir.path()).unwrap();
        let back = Registry::load(dir.path()).unwrap();
        assert_eq!(back, reg);
        assert_eq!(back.for_origin(&Origin::parse("https://github.com").unwrap()).count(), 1);
        assert_eq!(back.for_origin(&Origin::parse("https://gitlab.com").unwrap()).count(), 0);
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            assert_eq!(std::fs::metadata(registry_path(dir.path())).unwrap().permissions().mode() & 0o777, 0o600);
        }
        std::fs::write(registry_path(dir.path()), r#"{"logins":[{"id":"x","label":"x","site":{"origin":"http://x.com"},"vault":{"kind":"keychain","service":"x"}}]}"#).unwrap();
        assert!(Registry::load(dir.path()).is_err(), "an http:// binding is not loaded");
        let mut bad = entry("https://github.com");
        bad.vault = VaultItem::OnePassword { item: "-x".into(), vault: None };
        assert!(Registry::default().put(bad).is_err());
    }

    #[test]
    fn the_wire_names_match_the_exported_schemas() {
        let entry = serde_json::to_value(entry("https://github.com")).unwrap();
        let keys: std::collections::BTreeSet<String> = entry.as_object().unwrap().keys().cloned().collect();
        let wire = crate::wire_schema::wire_fields();
        let want: std::collections::BTreeSet<String> = wire["SavedLogin"].keys().cloned().collect();
        assert_eq!(keys, want);
        assert_eq!(entry["site"], json!({"origin": "https://github.com"}));
        let waiting = serde_json::to_value(crate::browser_wait::WaitingForOwner { session_id: "s".into(), reason: crate::browser_wait::WaitReason::TwoFactor, site: "github.com".into(), since: 1 }).unwrap();
        let keys: std::collections::BTreeSet<String> = waiting.as_object().unwrap().keys().cloned().collect();
        let want: std::collections::BTreeSet<String> = wire["BrowserWaiting"].keys().cloned().collect();
        assert_eq!(keys, want);
        assert_eq!(waiting["reason"], "two_factor");
    }

    #[test]
    fn an_address_that_carries_a_typed_secret_keeps_only_its_site() {
        let mut fp = Fingerprints::default();
        let secret = "p&ss +w%rd/x";
        fp.remember(&Secret::new(secret.into()));
        let form: String = url::form_urlencoded::byte_serialize(secret.as_bytes()).collect();
        let strict = form.replace('+', "%20");
        let twice: String = url::form_urlencoded::byte_serialize(form.as_bytes()).collect();
        for hidden in [secret.to_string(), form, strict, twice] {
            assert_eq!(fp.redact_url(&format!("https://a.example/in?user=me&pw={hidden}&x=1")), "https://a.example/[redacted]", "{hidden}");
        }
        assert_eq!(fp.redact_url("https://a.example/in?user=me&x=100%25+off"), "https://a.example/in?user=me&x=100%25+off");
        assert_eq!(fp.redact_url(&format!("mailto:{secret}")), "[redacted]");
    }

    #[test]
    fn fingerprints_redact_an_echoed_secret_without_keeping_it() {
        let mut fp = Fingerprints::default();
        let secret = Secret::new(CANARY.into());
        fp.remember(&secret);
        drop(secret);
        let page = format!("Your password is {CANARY}. Again: «{CANARY}» end");
        let out = fp.redact(&page);
        assert!(!out.contains(CANARY), "{out}");
        assert_eq!(out, "Your password is [redacted]. Again: «[redacted]» end");
        assert_eq!(fp.redact("nothing here"), "nothing here");
        assert!(!format!("{:?}", fp.seen).contains(CANARY));
    }

    #[test]
    fn a_secret_used_again_is_not_the_first_to_be_forgotten() {
        let secret = |n: usize| Secret::new(format!("made-up-{n:03}"));
        let mut typed = Fingerprints::default();
        (0..64).for_each(|n| typed.remember(&secret(n)));
        typed.remember(&secret(0));
        typed.remember(&secret(64));
        assert_eq!(typed.redact("made-up-001"), "made-up-001", "the oldest one makes room");
        for n in [0, 2, 64] {
            assert!(!typed.redact(secret(n).expose()).contains("made-up"), "{n}");
        }
    }
}

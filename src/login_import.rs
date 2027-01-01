//! Reading a password export from a browser or a password manager.
//!
//! The file is parsed in memory on this computer. The owner first sees what is in it, without the
//! passwords, and ticks what to save. What was parsed waits in memory for ten minutes at most, one
//! file at a time, and is zeroed when it goes. An error never repeats what the file holds.
//!
//! Notes, one-time codes and cards in an export are not read into the vault.

use crate::config::Config;
use crate::login_broker::Origin;
use crate::login_vault::{self, NewLogin, NewPassword};
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use std::sync::Mutex;
use std::time::{Duration, Instant};
use zeroize::Zeroizing;

pub const MAX_FILE_BYTES: usize = 32 * 1024 * 1024;
const MAX_ROWS: usize = 5_000;
/// Sites one login is saved for, when an export lists several.
const MAX_SITES: usize = 20;
const KEEP: Duration = Duration::from_secs(10 * 60);

type Text = Zeroizing<String>;

/// Text in a request or a file that may be a secret: zeroed when dropped, with no `Debug`. A value of
/// another kind reads as empty, so one odd entry does not spoil a whole file.
#[derive(Default)]
pub struct Hidden(pub Text);

impl<'de> Deserialize<'de> for Hidden {
    fn deserialize<D: serde::Deserializer<'de>>(from: D) -> std::result::Result<Self, D::Error> {
        Ok(match serde_json::Value::deserialize(from)? {
            serde_json::Value::String(text) => Hidden(Zeroizing::new(text)),
            _ => Hidden::default(),
        })
    }
}

/// One login as the export has it.
#[derive(Default)]
struct Found {
    title: String,
    sites: Vec<String>,
    username: Text,
    password: Text,
}

struct Export {
    /// What kind of file it was, for the owner.
    source: &'static str,
    found: Vec<Found>,
    /// Entries that are not logins (notes, cards, identities).
    others: usize,
}

const UNKNOWN: &str = "Heron can't read this file as a password export. Export your passwords as a CSV file (or 1PUX from 1Password, or JSON from Bitwarden) and drop that file.";
const ENCRYPTED: &str = "This export is encrypted, so Heron can't read it. Export again and choose the unencrypted format (CSV or JSON), then delete that file after importing.";

fn read(bytes: &[u8]) -> Result<Export> {
    if bytes.len() > MAX_FILE_BYTES {
        bail!("That file is too large to be a password export (the limit is 32 MB).");
    }
    if bytes.starts_with(b"PK\x03\x04") {
        return read_zip(bytes);
    }
    let text = std::str::from_utf8(bytes).map_err(|_| anyhow!(UNKNOWN))?;
    let text = text.trim_start_matches('\u{feff}');
    if text.trim_start().starts_with('{') {
        return read_bitwarden(text);
    }
    if text.trim_start().starts_with("-----BEGIN PGP") {
        bail!(ENCRYPTED);
    }
    read_csv(text)
}

// ---------------- CSV ----------------

/// Quoted fields, doubled quotes and line breaks inside quotes, as every browser writes them.
fn csv_rows(text: &str, comma: char) -> Result<Vec<Vec<Text>>> {
    let mut rows: Vec<Vec<Text>> = vec![];
    let mut row: Vec<Text> = vec![];
    let mut field = Text::default();
    let mut quoted = false;
    let mut chars = text.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            '"' if quoted && chars.peek() == Some(&'"') => {
                chars.next();
                field.push('"');
            }
            '"' if quoted => quoted = false,
            '"' if field.is_empty() => quoted = true,
            '\r' if !quoted && chars.peek() == Some(&'\n') => {}
            '\n' if !quoted => {
                row.push(std::mem::take(&mut field));
                rows.push(std::mem::take(&mut row));
                if rows.len() > MAX_ROWS + 1 {
                    bail!("That export has more than {MAX_ROWS} entries. Split it into smaller files.");
                }
            }
            c if c == comma && !quoted => row.push(std::mem::take(&mut field)),
            c => field.push(c),
        }
    }
    if quoted {
        bail!("That file ends in the middle of an entry. Export it again.");
    }
    if !field.is_empty() || !row.is_empty() {
        row.push(field);
        rows.push(row);
    }
    rows.retain(|r| r.iter().any(|f| !f.trim().is_empty()));
    Ok(rows)
}

fn read_csv(text: &str) -> Result<Export> {
    let first = text.lines().next().unwrap_or("");
    let comma = [',', ';', '\t'].into_iter().max_by_key(|c| (first.matches(*c).count(), *c == ',')).unwrap_or(',');
    let mut rows = csv_rows(text, comma)?.into_iter();
    let head: Vec<String> = rows.next().ok_or_else(|| anyhow!(UNKNOWN))?.iter().map(|h| h.trim().to_ascii_lowercase()).collect();
    let columns = |names: &[&str]| -> Vec<usize> { names.iter().filter_map(|n| head.iter().position(|h| h == n)).collect() };
    let password = columns(&["password", "login_password"]);
    let sites = columns(&["url", "login_uri", "website", "web site", "login url", "website address", "urls", "additional_urls"]);
    // Tried in order: Proton Pass and Dashlane leave the first one empty for some logins.
    let users = columns(&["username", "login_username", "user name", "email", "login", "username2", "username3"]);
    let title = columns(&["name", "title", "item name", "account"]);
    let kind = columns(&["type"]);
    if password.is_empty() || sites.is_empty() {
        bail!("Heron can't find the website and password columns in this file. Export your passwords as a CSV file with column names in the first line.");
    }
    let has = |name: &str| head.iter().any(|h| h == name);
    let source = if has("httprealm") {
        "Firefox"
    } else if has("login_uri") {
        "Bitwarden"
    } else if has("grouping") {
        "LastPass"
    } else if has("otpsecret") {
        "Dashlane"
    } else if has("otpauth") && has("favorite") {
        "1Password"
    } else if has("otpauth") {
        "Apple Passwords or Safari"
    } else if has("createtime") && has("vault") {
        "Proton Pass"
    } else if has("additional_urls") {
        "NordPass"
    } else if has("group") && has("title") {
        "KeePassXC"
    } else if head.first().is_some_and(|h| h == "name") && has("url") {
        "Chrome, Edge or Brave"
    } else {
        "CSV file"
    };
    let mut export = Export { source, found: vec![], others: 0 };
    for row in rows {
        let cell = |i: &usize| row.get(*i).map(|f| f.as_str()).unwrap_or("");
        let first = |cols: &[usize]| cols.iter().map(cell).find(|v| !v.trim().is_empty()).unwrap_or("").to_string();
        let kind = first(&kind);
        if !matches!(kind.trim().to_ascii_lowercase().as_str(), "" | "login" | "password") {
            export.others += 1;
            continue;
        }
        export.found.push(Found {
            title: first(&title),
            sites: sites.iter().flat_map(|i| split_sites(cell(i))).collect(),
            username: Zeroizing::new(first(&users).trim().to_string()),
            // A password keeps its spaces: they may be part of it.
            password: Zeroizing::new(first(&password)),
        });
    }
    Ok(export)
}

/// Bitwarden and NordPass put several addresses in one cell. An address may itself hold a comma.
fn split_sites(cell: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    for part in cell.trim().trim_matches(|c| c == '[' || c == ']').split([',', '\n']) {
        let part = part.trim().trim_matches('"');
        if part.is_empty() {
            continue;
        }
        if out.is_empty() || part.contains("://") {
            out.push(part.to_string());
        }
    }
    out
}

// ---------------- Bitwarden JSON ----------------

#[derive(Deserialize)]
struct BwFile {
    #[serde(default)]
    encrypted: bool,
    #[serde(default)]
    items: Vec<BwItem>,
}

#[derive(Deserialize)]
struct BwItem {
    #[serde(default)]
    name: Option<String>,
    #[serde(default)]
    login: Option<BwLogin>,
}

#[derive(Deserialize)]
struct BwLogin {
    #[serde(default)]
    uris: Option<Vec<BwUri>>,
    #[serde(default)]
    username: Option<Hidden>,
    #[serde(default)]
    password: Option<Hidden>,
}

#[derive(Deserialize)]
struct BwUri {
    #[serde(default)]
    uri: Option<String>,
}

fn read_bitwarden(text: &str) -> Result<Export> {
    // serde's own message can quote the file, so it is dropped.
    let file: BwFile = serde_json::from_str(text).map_err(|_| anyhow!(UNKNOWN))?;
    if file.encrypted {
        bail!(ENCRYPTED);
    }
    if file.items.is_empty() {
        bail!(UNKNOWN);
    }
    let mut export = Export { source: "Bitwarden", found: vec![], others: 0 };
    for item in file.items {
        let Some(login) = item.login else {
            export.others += 1;
            continue;
        };
        export.found.push(Found {
            title: item.name.unwrap_or_default(),
            sites: login.uris.unwrap_or_default().into_iter().filter_map(|u| u.uri).collect(),
            username: login.username.unwrap_or_default().0,
            password: login.password.unwrap_or_default().0,
        });
    }
    Ok(export)
}

// ---------------- 1Password 1PUX, and Dashlane's zip ----------------

fn read_zip(bytes: &[u8]) -> Result<Export> {
    let mut zip = zip::ZipArchive::new(std::io::Cursor::new(bytes)).map_err(|_| anyhow!(UNKNOWN))?;
    if let Some(data) = unzip(&mut zip, "export.data")? {
        return read_1pux(&data);
    }
    if let Some(data) = unzip(&mut zip, "credentials.csv")? {
        return Ok(Export { source: "Dashlane", ..read_csv(data.trim_start_matches('\u{feff}'))? });
    }
    bail!(UNKNOWN)
}

/// One named file out of the archive, up to the size limit whatever its header claims.
fn unzip(zip: &mut zip::ZipArchive<std::io::Cursor<&[u8]>>, name: &str) -> Result<Option<Text>> {
    use std::io::Read;
    let file = match zip.by_name(name) {
        Ok(f) => f,
        Err(zip::result::ZipError::FileNotFound) => return Ok(None),
        Err(_) => bail!(UNKNOWN),
    };
    let mut text = Text::default();
    file.take(MAX_FILE_BYTES as u64 + 1).read_to_string(&mut text).map_err(|_| anyhow!(UNKNOWN))?;
    if text.len() > MAX_FILE_BYTES {
        bail!("That file is too large to be a password export (the limit is 32 MB).");
    }
    Ok(Some(text))
}

#[derive(Deserialize)]
struct PuxFile {
    accounts: Vec<PuxAccount>,
}
#[derive(Deserialize)]
struct PuxAccount {
    #[serde(default)]
    vaults: Vec<PuxVault>,
}
#[derive(Deserialize)]
struct PuxVault {
    #[serde(default)]
    items: Vec<PuxItem>,
}
#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct PuxItem {
    #[serde(default)]
    overview: PuxOverview,
    #[serde(default)]
    details: PuxDetails,
}
#[derive(Deserialize, Default)]
struct PuxOverview {
    #[serde(default)]
    title: Option<String>,
    #[serde(default)]
    url: Option<String>,
    #[serde(default)]
    urls: Option<Vec<PuxUrl>>,
}
#[derive(Deserialize)]
struct PuxUrl {
    #[serde(default)]
    url: Option<String>,
}
#[derive(Deserialize, Default)]
#[serde(rename_all = "camelCase")]
struct PuxDetails {
    #[serde(default)]
    login_fields: Option<Vec<PuxField>>,
    /// Items of the "Password" kind keep it here.
    #[serde(default)]
    password: Option<Hidden>,
}
#[derive(Deserialize)]
struct PuxField {
    #[serde(default)]
    designation: Option<String>,
    #[serde(default)]
    value: Option<Hidden>,
}

fn read_1pux(text: &str) -> Result<Export> {
    let file: PuxFile = serde_json::from_str(text).map_err(|_| anyhow!(UNKNOWN))?;
    let mut export = Export { source: "1Password", found: vec![], others: 0 };
    for item in file.accounts.into_iter().flat_map(|a| a.vaults).flat_map(|v| v.items) {
        let mut found = Found { title: item.overview.title.unwrap_or_default(), ..Default::default() };
        for field in item.details.login_fields.unwrap_or_default() {
            match field.designation.as_deref() {
                Some("username") => found.username = field.value.unwrap_or_default().0,
                Some("password") => found.password = field.value.unwrap_or_default().0,
                _ => {}
            }
        }
        if found.password.is_empty() {
            found.password = item.details.password.unwrap_or_default().0;
        }
        found.sites = item.overview.url.into_iter().chain(item.overview.urls.unwrap_or_default().into_iter().filter_map(|u| u.url)).collect();
        if found.password.is_empty() && found.sites.is_empty() {
            export.others += 1;
            continue;
        }
        export.found.push(found);
    }
    Ok(export)
}

// ---------------- which site ----------------

/// The https site an exported address stands for, or why there is none.
pub(crate) fn site_of(raw: &str) -> Result<Origin, &'static str> {
    const NONE: &str = "It has no website address.";
    let raw = raw.trim();
    if raw.is_empty() {
        return Err(NONE);
    }
    let lower = raw.to_ascii_lowercase();
    let mut url = if raw.contains("://") {
        url::Url::parse(raw).map_err(|_| NONE)?
    } else if lower.starts_with("androidapp:") || lower.starts_with("mailto:") {
        return Err("It is for an app, not a website.");
    } else {
        url::Url::parse(&format!("https://{raw}")).map_err(|_| NONE)?
    };
    match url.scheme() {
        "https" => {}
        // Heron signs in over https only, and the same site answers there.
        "http" if url.port().is_none() => url = url::Url::parse(&url.as_str().replacen("http://", "https://", 1)).map_err(|_| NONE)?,
        "http" => return Err("Its address is not https, so Heron won't type a password there."),
        _ => return Err("It is for an app, not a website."),
    }
    let named = match url.host() {
        Some(url::Host::Domain(d)) => d.trim_end_matches('.').contains('.'),
        Some(_) => true,
        None => false,
    };
    if !named {
        return Err(NONE);
    }
    let _ = url.set_username("");
    let _ = url.set_password(None);
    Origin::of(&url)
}

// ---------------- what the owner sees ----------------

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RowState {
    /// Not in the vault yet.
    New,
    /// The vault has this username on this site with another password.
    Changed,
    /// Already saved, the same.
    Saved,
    /// Can't be saved; `note` says why.
    Skipped,
}

/// One line of the preview. There is no password in it.
#[derive(Clone, Debug, Serialize)]
pub struct Row {
    pub row: usize,
    pub title: String,
    pub site: String,
    pub username: String,
    pub state: RowState,
    #[serde(skip_serializing_if = "str::is_empty")]
    pub note: &'static str,
}

#[derive(Serialize)]
pub struct Preview {
    pub id: String,
    pub source: &'static str,
    pub rows: Vec<Row>,
    /// Notes, cards and the like, which were left alone.
    pub others: usize,
}

enum Plan {
    Add(NewLogin),
    Replace(NewPassword),
}

/// A parsed export waiting for the owner's choice.
struct Waiting {
    id: String,
    home: std::path::PathBuf,
    until: Instant,
    plans: Vec<Option<Plan>>,
}

static WAITING: Mutex<Vec<Waiting>> = Mutex::new(vec![]);

fn waiting() -> std::sync::MutexGuard<'static, Vec<Waiting>> {
    let mut list = WAITING.lock().unwrap_or_else(|e| e.into_inner());
    list.retain(|w| w.until > Instant::now());
    list
}

/// Drop parsed exports nobody came back for. Called by a timer the preview starts.
fn sweep() {
    drop(waiting());
}

/// Read an export and say what is in it. It replaces any earlier one still waiting.
pub fn preview(cfg: &Config, bytes: &[u8]) -> Result<Preview> {
    if !login_vault::available(cfg) {
        bail!("Heron's password vault needs the macOS Keychain or Windows Credential Manager, which this computer doesn't have.");
    }
    let export = read(bytes)?;
    let known = login_vault::known(cfg)?;
    let (mut rows, mut plans): (Vec<Row>, Vec<Option<Plan>>) = (vec![], vec![]);
    let mut seen: std::collections::HashMap<(String, String), usize> = Default::default();
    let mut add = |found: &Found, site: Result<Origin, &'static str>| {
        let shown = |s: &str, max: usize| crate::hidden_text::strip(s).0.chars().filter(|c| !c.is_control()).take(max).collect::<String>();
        let (state, note, plan, title) = match &site {
            Err(why) => (RowState::Skipped, *why, None, shown(&found.title, 60)),
            Ok(_) if found.password.trim().is_empty() => (RowState::Skipped, "It has no password. It may use a passkey.", None, shown(&found.title, 60)),
            Ok(site) => {
                let title = login_vault::clean_label(&found.title, &found.username, &found.password, site);
                let key = (site.as_str().to_string(), found.username.to_string());
                if let Some(before) = seen.get(&key) {
                    let same = match &plans[*before] {
                        Some(Plan::Add(l)) => *l.password == *found.password,
                        Some(Plan::Replace(p)) => *p.password == *found.password,
                        None => known.iter().any(|k| k.site == *site && *k.username == *found.username && k.same_password(&found.password)),
                    };
                    if same {
                        return; // the same login twice in one file
                    }
                    (RowState::Skipped, "The file has this username twice, with another password. Heron takes the first one.", None, title)
                } else {
                    seen.insert(key, plans.len());
                    match known.iter().find(|k| k.site == *site && *k.username == *found.username) {
                        Some(k) if k.same_password(&found.password) => (RowState::Saved, "", None, title),
                        Some(k) => (RowState::Changed, "", Some(Plan::Replace(NewPassword { id: k.id.clone(), seal: k.seal.clone(), site: site.clone(), username: found.username.clone(), password: found.password.clone() })), title),
                        None => (RowState::New, "", Some(Plan::Add(NewLogin { label: title.clone(), named: false, site: site.clone(), username: found.username.clone(), password: found.password.clone() })), title),
                    }
                }
            }
        };
        let plan = match plan {
            Some(p) if !login_vault::fits(&found.username, &found.password) => {
                drop(p);
                rows.push(Row { row: plans.len(), title, site: site.map(|s| s.host().to_string()).unwrap_or_default(), username: shown(&found.username, 120), state: RowState::Skipped, note: "Its username or password is too long or has a line break." });
                plans.push(None);
                return;
            }
            p => p,
        };
        rows.push(Row { row: plans.len(), title, site: site.map(|s| s.host().to_string()).unwrap_or_default(), username: shown(&found.username, 120), state, note });
        plans.push(plan);
    };
    for found in &export.found {
        let mut sites: Vec<Origin> = vec![];
        let mut why = "It has no website address.";
        let mut too_many = false;
        for raw in &found.sites {
            match site_of(raw) {
                Ok(site) if !sites.contains(&site) && sites.len() < MAX_SITES => sites.push(site),
                Ok(site) => too_many |= !sites.contains(&site),
                Err(reason) => why = reason,
            }
        }
        if sites.is_empty() {
            add(found, Err(why));
        }
        for site in sites {
            add(found, Ok(site));
        }
        if too_many {
            add(found, Err("It lists more than 20 sites. Heron takes the first 20."));
        }
    }
    if rows.is_empty() {
        bail!("There are no website logins in this file.");
    }
    if rows.len() > MAX_ROWS {
        bail!("That export has more than {MAX_ROWS} entries. Split it into smaller files.");
    }
    let id = uuid::Uuid::new_v4().simple().to_string();
    let mut list = waiting();
    list.retain(|w| w.home != cfg.home);
    list.push(Waiting { id: id.clone(), home: cfg.home.clone(), until: Instant::now() + KEEP, plans });
    drop(list);
    if let Ok(runtime) = tokio::runtime::Handle::try_current() {
        runtime.spawn(async {
            tokio::time::sleep(KEEP + Duration::from_secs(1)).await;
            sweep();
        });
    }
    Ok(Preview { id, source: export.source, rows, others: export.others })
}

#[derive(Debug, PartialEq, Eq, Serialize)]
pub struct Saved {
    pub added: usize,
    pub updated: usize,
}

/// Save the ticked rows. The parsed file is dropped, whether or not saving works.
pub fn commit(cfg: &Config, id: &str, rows: &[usize]) -> Result<Saved> {
    let mut plans = {
        let mut list = waiting();
        let at = list.iter().position(|w| w.id == id && w.home == cfg.home).ok_or_else(|| anyhow!("That import has expired. Drop the file again."))?;
        list.remove(at).plans
    };
    let (mut new, mut passwords) = (vec![], vec![]);
    for row in rows {
        match plans.get_mut(*row).and_then(Option::take) {
            Some(Plan::Add(login)) => new.push(login),
            Some(Plan::Replace(password)) => passwords.push(password),
            None => {}
        }
    }
    if new.is_empty() && passwords.is_empty() {
        bail!("Nothing was ticked, so nothing was saved.");
    }
    let saved = Saved { added: new.len(), updated: passwords.len() };
    login_vault::save_all(cfg, new, passwords)?;
    Ok(saved)
}

pub fn cancel(cfg: &Config, id: &str) {
    waiting().retain(|w| !(w.id == id && w.home == cfg.home));
}

/// Whether text or a file looks like a password export, so it is kept out of a conversation.
pub fn looks_like_export(name: &str, bytes: &[u8]) -> bool {
    if name.to_ascii_lowercase().ends_with(".1pux") {
        return true;
    }
    let Ok(text) = std::str::from_utf8(&bytes[..bytes.len().min(MAX_FILE_BYTES)]) else { return false };
    let text = text.trim_start_matches('\u{feff}').trim_start();
    if text.starts_with('{') {
        return serde_json::from_str::<BwFile>(text).is_ok_and(|f| f.items.iter().any(|i| i.login.as_ref().is_some_and(|l| l.password.as_ref().is_some_and(|p| !p.0.is_empty()))));
    }
    // The column names alone, as in a template or a question about one, hold no secret.
    text.lines().filter(|l| !l.trim().is_empty()).count() > 1 && read_csv(text).is_ok_and(|e| e.found.iter().any(|f| !f.password.trim().is_empty()))
}

#[cfg(test)]
mod tests {
    use super::*;

    const CANARY: &str = "canary,\"Zq7\" import";

    fn desk() -> (tempfile::TempDir, Config) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().to_path_buf(), ..Default::default() };
        cfg.enroll_test_vault();
        (dir, cfg)
    }

    fn quoted(text: &str) -> String {
        format!("\"{}\"", text.replace('"', "\"\""))
    }

    /// (source, title, site, username) of the one login in `file`.
    fn only(file: &[u8]) -> (&'static str, String, String, String) {
        let mut export = read(file).unwrap_or_else(|e| panic!("{e}"));
        assert_eq!(export.found.len(), 1);
        let f = export.found.remove(0);
        assert_eq!(f.password.as_str(), CANARY);
        (export.source, f.title.clone(), f.sites.first().cloned().unwrap_or_default(), f.username.to_string())
    }

    #[test]
    fn every_supported_csv_is_read_by_its_column_names() {
        let pw = quoted(CANARY);
        let url = "https://github.com/login";
        for (source, head, row) in [
            ("Chrome, Edge or Brave", "name,url,username,password,note", format!("GitHub,{url},ada,{pw},")),
            ("Apple Passwords or Safari", "Title,URL,Username,Password,Notes,OTPAuth", format!("GitHub,{url},ada,{pw},\"two\nlines\",")),
            ("Firefox", "\"url\",\"username\",\"password\",\"httpRealm\",\"formActionOrigin\",\"guid\",\"timeCreated\",\"timeLastUsed\",\"timePasswordChanged\"", format!("\"{url}\",\"ada\",{pw},,\"https://github.com\",\"{{x}}\",\"1\",\"1\",\"1\"")),
            ("1Password", "Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes", format!("GitHub,{url},ada,{pw},,false,false,,")),
            ("Bitwarden", "folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp", format!(",,login,GitHub,,,0,\"{url},androidapp://com.github\",ada,{pw},")),
            ("LastPass", "url,username,password,totp,extra,name,grouping,fav", format!("{url},ada,{pw},,,GitHub,Work,0")),
            ("Dashlane", "username,username2,username3,title,password,note,url,category,otpSecret", format!("ada,,,GitHub,{pw},,{url},,")),
            ("Proton Pass", "type,name,url,email,username,password,note,totp,createTime,modifyTime,vault", format!("login,GitHub,{url},ada,,{pw},,,1,1,Personal")),
            ("NordPass", "name,url,additional_urls,username,password,note,type", format!("GitHub,{url},,ada,{pw},,password")),
            ("KeePassXC", "\"Group\",\"Title\",\"Username\",\"Password\",\"URL\",\"Notes\",\"TOTP\"", format!("\"Root\",\"GitHub\",\"ada\",{pw},\"{url}\",\"\",\"\"")),
        ] {
            for (bom, end) in [("", "\n"), ("\u{feff}", "\r\n")] {
                let got = only(format!("{bom}{head}{end}{row}{end}").as_bytes());
                assert_eq!((got.0, got.2.as_str(), got.3.as_str()), (source, url, "ada"), "{head}");
                assert!(got.1 == "GitHub" || source == "Firefox");
            }
        }
    }

    #[test]
    fn a_login_changed_after_the_preview_is_not_replaced_or_doubled() {
        let (_dir, cfg) = desk();
        let file = |rows: &str| format!("name,url,username,password,note\n{rows}").into_bytes();
        let known = || login_vault::known(&cfg).unwrap();
        let first = preview(&cfg, &file("A,https://a.example,ada,one-pass,\n")).unwrap();
        commit(&cfg, &first.id, &[0]).unwrap();
        let again = preview(&cfg, &file("A,https://a.example,ada,old-pass,\nB,https://b.example,ada,two-pass,\n")).unwrap();
        login_vault::change(&cfg, &known()[0].id, login_vault::Change { password: Some(zeroize::Zeroizing::new("newest-pass".into())), ..Default::default() }).unwrap();
        assert!(commit(&cfg, &again.id, &[0, 1]).unwrap_err().to_string().contains("changed meanwhile"));
        assert!(known().len() == 1 && known()[0].same_password("newest-pass"));

        let new = preview(&cfg, &file("B,https://b.example,ada,two-pass,\n")).unwrap();
        login_vault::add(&cfg, NewLogin { label: "B".into(), named: true, site: site_of("https://b.example").unwrap(), username: zeroize::Zeroizing::new("ada".into()), password: zeroize::Zeroizing::new("typed-pass".into()) }).unwrap();
        assert!(commit(&cfg, &new.id, &[0]).unwrap_err().to_string().contains("added meanwhile"));
        assert_eq!(known().len(), 2);
    }

    fn zipped(name: &str, text: &str) -> Vec<u8> {
        use std::io::Write;
        let mut out = std::io::Cursor::new(vec![]);
        let mut zip = zip::ZipWriter::new(&mut out);
        zip.start_file(name, zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated)).unwrap();
        zip.write_all(text.as_bytes()).unwrap();
        zip.finish().unwrap();
        out.into_inner()
    }

    #[test]
    fn json_and_zip_exports_are_read() {
        let bitwarden = serde_json::json!({"encrypted": false, "folders": [], "items": [
            {"type": 1, "name": "GitHub", "login": {"uris": [{"match": null, "uri": "https://github.com"}], "username": "ada", "password": CANARY, "totp": null}},
            {"type": 2, "name": "A note", "secureNote": {"type": 0}},
        ]}).to_string();
        assert_eq!(only(bitwarden.as_bytes()).0, "Bitwarden");
        let item = serde_json::json!({"uuid": "x", "state": "active", "categoryUuid": "001", "overview": {"title": "GitHub", "url": "https://github.com", "urls": [{"label": "website", "url": "https://github.com"}]}, "details": {"loginFields": [{"value": "ada", "designation": "username"}, {"value": CANARY, "designation": "password"}, {"value": 7, "designation": ""}], "notesPlain": ""}});
        let pux = serde_json::json!({"accounts": [{"attrs": {}, "vaults": [{"attrs": {}, "items": [item]}]}]}).to_string();
        assert_eq!(only(&zipped("export.data", &pux)), ("1Password", "GitHub".into(), "https://github.com".into(), "ada".into()));
        let csv = format!("username,username2,username3,title,password,note,url,category,otpSecret\nada,,,GitHub,{},,https://github.com,,\n", quoted(CANARY));
        assert_eq!(only(&zipped("credentials.csv", &csv)).0, "Dashlane");
    }

    #[test]
    fn what_cannot_be_read_is_refused_without_repeating_it() {
        const CANARY: &str = "canary-Zq7";
        for (file, says) in [
            (format!("{{\"encrypted\": true, \"passwordProtected\": true, \"data\": \"{CANARY}\"}}").into_bytes(), "encrypted"),
            (format!("{{\"items\": \"{CANARY}\"}}").into_bytes(), "can't read"),
            (format!("site;pass\nx;{CANARY}").into_bytes(), "can't find the website and password columns"),
            (format!("name,url,username,password\nx,y,z,\"{CANARY}").into_bytes(), "middle of an entry"),
            (zipped("other.txt", CANARY), "can't read"),
            (vec![0xff, 0xfe, 0x00], "can't read"),
            (b"-----BEGIN PGP MESSAGE-----".to_vec(), "encrypted"),
            (vec![], "can't read"),
        ] {
            let err = format!("{:#}", read(&file).err().expect(says));
            assert!(err.contains(says) && !err.contains("canary"), "{err}");
        }
        // The size is what comes out, whatever the archive says.
        let bomb = zipped("export.data", &" ".repeat(MAX_FILE_BYTES + 10));
        assert!(bomb.len() < 100_000 && read(&bomb).err().unwrap().to_string().contains("too large"));
    }

    #[tokio::test]
    async fn the_file_tools_do_not_show_an_export_with_a_plain_name() {
        let dir = tempfile::tempdir().unwrap();
        let ctx = crate::tools::ToolCtx { workspace: dunce::canonicalize(dir.path()).unwrap(), ..crate::permissions::test_ctx(false) };
        std::fs::write(ctx.workspace.join("export.csv"), "name,url,username,password\nShop,https://shop.example,ada,s3cret-9\n").unwrap();
        std::fs::write(ctx.workspace.join("prices.csv"), "name,price\nShop,3\n").unwrap();
        let tools = crate::tools::fs::tools();
        let tool = |name: &str| tools.iter().find(|t| t.name == name).unwrap().run;
        let err = tool("read_file")(&serde_json::json!({"path": "export.csv"}), &ctx).await.unwrap_err().to_string();
        assert!(err.contains("Passwords page") && !err.contains("s3cret"), "{err}");
        assert!(tool("read_file")(&serde_json::json!({"path": "prices.csv"}), &ctx).await.unwrap().contains("Shop,3"));
        let found = tool("search_files")(&serde_json::json!({"pattern": "Shop"}), &ctx).await.unwrap();
        assert!(found.contains("prices.csv") && found.contains("export.csv left out") && !found.contains("s3cret"), "{found}");
    }

    #[test]
    fn addresses_become_https_sites_or_a_reason() {
        for (raw, site) in [("https://GitHub.com/login?x=1", "https://github.com"), ("http://example.com/a", "https://example.com"), ("example.com/login", "https://example.com"), ("https://example.com:8443", "https://example.com:8443"), ("https://ada:pw@example.com", "https://example.com"), ("https://192.168.1.1", "https://192.168.1.1")] {
            assert_eq!(site_of(raw).unwrap().as_str(), site, "{raw}");
        }
        for raw in ["", "http://sn", "https://localhost", "android://hash@com.app/", "androidapp://com.app", "http://example.com:8080", "file:///x", "GitHub", "javascript:alert(1)"] {
            assert!(site_of(raw).is_err(), "{raw}");
        }
    }

    #[test]
    fn the_preview_sorts_new_changed_and_saved_and_only_ticked_rows_are_kept() {
        let (_dir, cfg) = desk();
        let file = |rows: &str| format!("name,url,username,password,note\n{rows}").into_bytes();
        let first = preview(&cfg, &file("A,https://a.example,ada,one-pass,\nB,https://b.example,ada,two-pass,\n")).unwrap();
        assert_eq!(commit(&cfg, &first.id, &[0, 1]).unwrap(), Saved { added: 2, updated: 0 });
        assert!(commit(&cfg, &first.id, &[0]).unwrap_err().to_string().contains("expired"), "an import is used once");
        let again = preview(&cfg, &file("A,https://a.example,ada,one-pass,\nB,https://b.example,ada,newer-pass,\nC,https://c.example,ada,three-pass,\nC,https://c.example,ada,three-pass,\nC,https://c.example,ada,other-pass,\nD,,ada,x-pass,\nE,https://e.example,ada,,\n")).unwrap();
        let states: Vec<RowState> = again.rows.iter().map(|r| r.state).collect();
        assert_eq!(states, [RowState::Saved, RowState::Changed, RowState::New, RowState::Skipped, RowState::Skipped, RowState::Skipped]);
        assert!(!serde_json::to_string(&again).unwrap().contains("-pass"), "no password in the preview");
        assert_eq!(commit(&cfg, &again.id, &[0, 1, 3, 99]).unwrap(), Saved { added: 0, updated: 1 });
        let known = login_vault::known(&cfg).unwrap();
        assert_eq!(known.len(), 2, "the row that was not ticked is not saved");
        assert!(known.iter().any(|k| k.site.host() == "b.example" && k.same_password("newer-pass")));
        // A login that moved to another site after the file was read does not get that file's password.
        let late = preview(&cfg, &file("B,https://b.example,ada,late-pass,\n")).unwrap();
        let b = known.iter().find(|k| k.site.host() == "b.example").unwrap().id.clone();
        login_vault::change(&cfg, &b, login_vault::Change { label: None, site: Some(site_of("moved.example").unwrap()), username: None, password: Some(Text::new("moved-pass".into())) }).unwrap();
        assert!(commit(&cfg, &late.id, &[0]).unwrap_err().to_string().contains("changed meanwhile"));
        assert!(login_vault::known(&cfg).unwrap().iter().any(|k| k.site.host() == "moved.example" && k.same_password("moved-pass")));
        // One waiting import at a time, and none after cancelling.
        let old = preview(&cfg, &file("X,https://x.example,ada,p-pass,\n")).unwrap();
        let new = preview(&cfg, &file("Y,https://y.example,ada,p-pass,\n")).unwrap();
        assert!(commit(&cfg, &old.id, &[0]).is_err());
        cancel(&cfg, &new.id);
        assert!(commit(&cfg, &new.id, &[0]).is_err());
    }

    #[test]
    fn a_login_for_several_sites_gets_a_row_for_each() {
        let (_dir, cfg) = desk();
        let file = b"folder,favorite,type,name,notes,fields,reprompt,login_uri,login_username,login_password,login_totp\n,,login,Shop,,,0,\"https://shop.example,https://shop.example/x,https://shop.test\",ada,a-pass,\n,,note,N,,,0,,,,\n";
        let got = preview(&cfg, file).unwrap();
        assert_eq!(got.rows.iter().map(|r| r.site.as_str()).collect::<Vec<_>>(), ["shop.example", "shop.test"]);
        assert_eq!(got.others, 1);
        cancel(&cfg, &got.id);
    }

    #[test]
    fn a_password_export_is_recognised_in_the_chat_and_a_plain_table_is_not() {
        assert!(looks_like_export("x.csv", b"name,url,username,password\nA,https://a.example,ada,pw\n"));
        assert!(looks_like_export("Backup.1PUX", b"PK"));
        assert!(!looks_like_export("x.csv", b"name,url,username,password\n"), "column names alone hold no secret");
        assert!(!looks_like_export("x.csv", b"name,price\nA,3\n"));
        assert!(!looks_like_export("x.json", b"{\"items\": [{\"name\": \"a\"}]}"));
        let refused = crate::senses::parse(&[serde_json::json!({"name": "x.csv", "text": "name,url,username,password\nA,https://a.example,ada,s3cret\n"})]).err().unwrap();
        assert!(refused.contains("Passwords page") && !refused.contains("s3cret"), "{refused}");
    }
}

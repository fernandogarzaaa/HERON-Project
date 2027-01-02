//! Optional Google and Microsoft 365 OAuth 2.0 connections, up to five accounts per provider.
//! Public desktop clients use authorization-code + PKCE. Google also wants its desktop app's client
//! secret. The client comes from the build or is the owner's own app (`own_client.rs`).
//! All API permissions are read-only. Each account is one vault-only record (`oauth_<p>_<id>`),
//! listed in the provider's registry (`oauth_<p>_accounts`). Tokens are never in config.toml,
//! API responses, audit logs, or the model prompt.
use crate::app::App;
use crate::config::Config;
use crate::util::{now_ts, preview};
use anyhow::{bail, Context, Result};
use base64::{engine::general_purpose::URL_SAFE_NO_PAD, Engine as _};
use chrono::{DateTime, Duration as ChronoDuration, NaiveDate, Utc};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use sha2::{Digest, Sha256};
use std::collections::HashMap;
use std::sync::{Arc, LazyLock, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use url::Url;

// Serialize credential installation and rotation, sync commits, the migration and disconnect.
// A delayed network response must never restore an account's records after the user
// disconnects it. Not re-entrant: each entry point takes it once, and helpers assume it is held.
static SOURCE_WRITES: Mutex<()> = Mutex::new(());
// Provider-derived memory commits and user-facing account disconnect share
// this async gate. A disconnect must wait for any accepted in-flight
// embedding/save, then remove its resulting memories before returning.
pub(crate) static OAUTH_LEARNING_COMMIT: tokio::sync::Mutex<()> =
    tokio::sync::Mutex::const_new(());
// One full sync per account, from the token refresh to the final commit, keyed by
// `<provider>:<id>`. Two accounts of one provider sync at once, each rotating only its own token.
static SYNC_LOCKS: LazyLock<Mutex<HashMap<String, Arc<tokio::sync::Mutex<()>>>>> = LazyLock::new(Default::default);

/// The most accounts one provider may hold.
pub const MAX_ACCOUNTS_PER_PROVIDER: usize = 5;

/// The fixed message for any failure outside the closed list.
pub const GENERIC_FAILURE: &str = "The sign-in couldn't be completed. Try again.";

fn source_writes() -> MutexGuard<'static, ()> {
    SOURCE_WRITES.lock().unwrap_or_else(|e| e.into_inner())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Provider {
    Google,
    Microsoft,
}
impl Provider {
    pub const ALL: [Provider; 2] = [Provider::Google, Provider::Microsoft];

    pub fn parse(s: &str) -> Result<Self> {
        match s {
            "google" => Ok(Self::Google),
            "microsoft" => Ok(Self::Microsoft),
            _ => bail!("Unknown OAuth provider."),
        }
    }
    pub fn name(self) -> &'static str {
        match self { Self::Google => "google", Self::Microsoft => "microsoft" }
    }
    /// The provider's name as people write it.
    pub fn label(self) -> &'static str {
        match self { Self::Google => "Google", Self::Microsoft => "Microsoft" }
    }
    fn authorize_url(self) -> &'static str {
        match self {
            Self::Google => "https://accounts.google.com/o/oauth2/v2/auth",
            Self::Microsoft => "https://login.microsoftonline.com/common/oauth2/v2.0/authorize",
        }
    }
    fn token_url(self) -> &'static str {
        match self {
            Self::Google => "https://oauth2.googleapis.com/token",
            Self::Microsoft => "https://login.microsoftonline.com/common/oauth2/v2.0/token",
        }
    }
    fn scopes(self) -> &'static str {
        match self {
            Self::Google => "openid email https://www.googleapis.com/auth/gmail.readonly https://www.googleapis.com/auth/calendar.readonly",
            // openid returns the ID token that says which account signed in.
            Self::Microsoft => "openid offline_access User.Read Mail.Read Calendars.Read",
        }
    }
    /// An entry of the single-account layout from before this version. Only the migration reads them.
    fn legacy_key(self, field: &str) -> String {
        format!("oauth_{}_{}", self.name(), field)
    }
    /// The registry: this provider's account IDs, in the order they were added.
    pub fn registry_key(self) -> String {
        format!("oauth_{}_accounts", self.name())
    }
    /// The base of every account's mail source.
    pub fn mail_base(self) -> &'static str {
        match self { Self::Google => "google_email", Self::Microsoft => "microsoft_email" }
    }
    /// The base of every account's calendar source.
    pub fn calendar_base(self) -> &'static str {
        match self { Self::Google => "google_calendar", Self::Microsoft => "microsoft_calendar" }
    }
    /// The provider whose mail or calendar base this is.
    pub fn of_base(base: &str) -> Option<Provider> {
        Provider::ALL.into_iter().find(|p| p.mail_base() == base || p.calendar_base() == base)
    }
}

/// Whether `id` has the account ID form: 32 lowercase hex characters.
pub fn is_account_id(id: &str) -> bool {
    id.len() == 32 && id.bytes().all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

/// What a Microsoft subject starts with since Heron keyed it by tenant: this, the tenant ID,
/// `/v2.0:` and the `sub`. A stored subject without it is from before, and names no tenant.
const MICROSOFT_SUBJECT_PREFIX: &str = "heron-oidc-v1:https://login.microsoftonline.com/";

/// The `sub` inside a tenant-qualified Microsoft subject. The tenant is a UUID, so the first
/// `/v2.0:` ends it.
fn bare_microsoft_subject(subject: &str) -> Option<&str> {
    subject.strip_prefix(MICROSOFT_SUBJECT_PREFIX)?.split_once("/v2.0:").map(|(_, sub)| sub)
}

/// The ID of the account `sub` of `provider`: the first 32 hex characters of a SHA-256. The same
/// every time, and it never contains the raw `sub`.
pub fn account_id(provider: Provider, sub: &str) -> String {
    let digest = Sha256::digest(format!("heron-oauth-account\n{}\n{sub}", provider.name()).as_bytes());
    digest.iter().take(16).map(|b| format!("{b:02x}")).collect()
}

/// One account: its provider and account ID.
#[derive(Clone, Debug, PartialEq, Eq, Hash)]
pub struct AccountRef {
    pub provider: Provider,
    pub id: String,
}
impl AccountRef {
    pub fn new(provider: Provider, id: impl Into<String>) -> Self {
        AccountRef { provider, id: id.into() }
    }
    /// The account named by `id`, when it has the account ID form.
    pub fn parse(provider: Provider, id: &str) -> Option<Self> {
        is_account_id(id).then(|| AccountRef::new(provider, id))
    }
    pub fn record_key(&self) -> String {
        format!("oauth_{}_{}", self.provider.name(), self.id)
    }
    pub fn mail_source(&self) -> String {
        format!("{}:{}", self.provider.mail_base(), self.id)
    }
    pub fn calendar_source(&self) -> String {
        format!("{}:{}", self.provider.calendar_base(), self.id)
    }
    fn lock_key(&self) -> String {
        format!("{}:{}", self.provider.name(), self.id)
    }
}

/// An account's vault record.
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
pub struct AccountRecord {
    pub refresh_token: Option<String>,
    pub client_id: Option<String>,
    pub epoch: String,
    pub label: Option<String>,
    pub needs_sign_in: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sign_in_reason: Option<String>,
}
impl AccountRecord {
    /// It can sync: it holds a token and a client ID, and the provider hasn't rejected the token.
    pub fn connected(&self) -> bool {
        self.refresh_token.as_deref().is_some_and(|t| !t.is_empty())
            && self.client_id.as_deref().is_some_and(|c| !c.is_empty())
            && !self.needs_sign_in
    }
}

/// What the vault holds for an account's record.
enum Stored {
    Missing,
    /// There, but not a record. Every caller treats it as "no record"; the migration leaves it alone.
    Unreadable,
    Found(AccountRecord),
}

fn read_stored(cfg: &Config, account: &AccountRef) -> Result<Stored> {
    let Some(text) = cfg.vault_only_secret_checked(&account.record_key())? else { return Ok(Stored::Missing) };
    Ok(match serde_json::from_str(&text) {
        Ok(record) => Stored::Found(record),
        Err(_) => {
            eprintln!("HERON OAuth: the record of {} account {} is damaged; it shows as signed out.", account.provider.name(), account.id);
            Stored::Unreadable
        }
    })
}

/// An account's record, read with a verified read. A damaged record is "no record".
pub fn read_record(cfg: &Config, account: &AccountRef) -> Result<Option<AccountRecord>> {
    Ok(match read_stored(cfg, account)? {
        Stored::Found(record) => Some(record),
        Stored::Missing | Stored::Unreadable => None,
    })
}

pub(crate) fn write_record(cfg: &Config, account: &AccountRef, record: &AccountRecord) -> Result<()> {
    cfg.store_vault_only_secret(&account.record_key(), &serde_json::to_string(record)?)
}

/// The provider's listed account IDs, with a verified read. Malformed entries are skipped.
pub fn read_registry(cfg: &Config, provider: Provider) -> Result<Vec<String>> {
    let text = cfg.vault_only_secret_checked(&provider.registry_key())?.unwrap_or_default();
    let mut ids: Vec<String> = vec![];
    for entry in text.split(',').map(str::trim).filter(|e| !e.is_empty()) {
        if !is_account_id(entry) {
            eprintln!("HERON OAuth: skipped a malformed entry in the {} account list.", provider.name());
        } else if !ids.iter().any(|i| i == entry) {
            ids.push(entry.to_string());
        }
    }
    Ok(ids)
}

fn write_registry(cfg: &Config, provider: Provider, ids: &[String]) -> Result<()> {
    if ids.is_empty() {
        cfg.delete_vault_only_secret(&provider.registry_key())
    } else {
        cfg.store_vault_only_secret(&provider.registry_key(), &ids.join(","))
    }
}

/// List the account. The caller holds `SOURCE_WRITES`.
fn registry_add(cfg: &Config, account: &AccountRef) -> Result<()> {
    let mut ids = read_registry(cfg, account.provider)?;
    if !ids.contains(&account.id) {
        ids.push(account.id.clone());
        write_registry(cfg, account.provider, &ids)?;
    }
    Ok(())
}

/// Unlist the account. The caller holds `SOURCE_WRITES`.
fn registry_remove(cfg: &Config, account: &AccountRef) -> Result<()> {
    let mut ids = read_registry(cfg, account.provider)?;
    if ids.contains(&account.id) {
        ids.retain(|i| *i != account.id);
        write_registry(cfg, account.provider, &ids)?;
    }
    Ok(())
}

/// A listed account as Settings shows it. Never holds a token, `sub` or epoch.
#[derive(Clone, Debug, PartialEq)]
pub struct AccountSummary {
    pub account: AccountRef,
    pub label: Option<String>,
    pub connected: bool,
    pub needs_sign_in: bool,
    pub sign_in_reason: Option<String>,
}
impl Serialize for AccountSummary {
    fn serialize<S: serde::Serializer>(&self, s: S) -> std::result::Result<S::Ok, S::Error> {
        #[derive(Serialize)]
        struct Wire<'a> {
            id: &'a str,
            label: &'a Option<String>,
            connected: bool,
            needs_sign_in: bool,
            #[serde(skip_serializing_if = "Option::is_none")]
            sign_in_reason: &'a Option<String>,
        }
        Wire {
            id: &self.account.id,
            label: &self.label,
            connected: self.connected,
            needs_sign_in: self.needs_sign_in,
            sign_in_reason: &self.sign_in_reason,
        }.serialize(s)
    }
}

/// Every listed account of the provider, in the order added. A listed account with no readable
/// record is signed out.
pub fn accounts(cfg: &Config, provider: Provider) -> Result<Vec<AccountSummary>> {
    read_accounts(cfg, provider, |_, _| {})
}

fn read_accounts(cfg: &Config, provider: Provider, mut seen: impl FnMut(&AccountRef, &AccountRecord)) -> Result<Vec<AccountSummary>> {
    let mut out = vec![];
    for id in read_registry(cfg, provider)? {
        let account = AccountRef::new(provider, id);
        let record = read_record(cfg, &account)?;
        let verified = record.as_ref().filter(|r| r.connected());
        if let Some(r) = verified {
            seen(&account, r);
        }
        let connected = verified.is_some();
        let (label, sign_in_reason) = match record {
            Some(r) => (r.label, if connected { None } else { r.sign_in_reason }),
            None => (None, None),
        };
        out.push(AccountSummary { label, connected, needs_sign_in: !connected, sign_in_reason, account });
    }
    Ok(out)
}

pub(crate) fn source_accounts(app: &App, provider: Provider) -> Result<Vec<AccountSummary>> {
    let _guard = source_writes();
    let mut verified = HashMap::new();
    let accounts = read_accounts(&app.cfg(), provider, |account, record| {
        verified.insert(account.clone(), crate::util::sha256_hex(record.epoch.as_bytes()));
    });
    if accounts.is_err() {
        verified.clear();
    }
    app.search_access.replace_accounts(provider, verified);
    accounts
}

pub(crate) fn connected_sources(app: &App, provider: Provider) -> Result<Vec<AccountRef>> {
    Ok(source_accounts(app, provider)?.into_iter().filter(|a| a.connected).map(|a| a.account).collect())
}

/// The provider's connected accounts: the ones that can sync.
pub fn connected_accounts(cfg: &Config, provider: Provider) -> Result<Vec<AccountRef>> {
    Ok(accounts(cfg, provider)?.into_iter().filter(|a| a.connected).map(|a| a.account).collect())
}

pub fn any_listed(cfg: &Config, provider: Provider) -> Result<bool> {
    Ok(!read_registry(cfg, provider)?.is_empty())
}

pub fn is_listed(cfg: &Config, account: &AccountRef) -> Result<bool> {
    Ok(read_registry(cfg, account.provider)?.contains(&account.id))
}

/// The client ID of the most recently added listed account that has one.
pub fn stored_client_id(cfg: &Config, provider: Provider) -> Result<Option<String>> {
    for id in read_registry(cfg, provider)?.into_iter().rev() {
        if let Some(client) = read_record(cfg, &AccountRef::new(provider, id))?.and_then(|r| r.client_id).filter(|c| !c.is_empty()) {
            return Ok(Some(client));
        }
    }
    Ok(None)
}

/// The upgrade from the single-account layout is incomplete: the old refresh token is still there.
pub fn upgrade_pending(cfg: &Config, provider: Provider) -> Result<bool> {
    let key = provider.legacy_key("refresh_token");
    Ok(cfg.vault_only_secret_checked(&key)?.is_some() || cfg.fallback_file_secret(&key)?.is_some())
}

/// The single-account connection from before this version, as its old entries hold it.
#[derive(Clone, Debug, PartialEq)]
pub struct LegacyEntry {
    /// The old refresh token, when it is in the vault. A token only in the fallback file is never used.
    pub refresh_in_vault: Option<String>,
    pub refresh_in_file: bool,
    pub subject: Option<String>,
    pub client_id: Option<String>,
    pub label: Option<String>,
}
impl LegacyEntry {
    /// The account the old connection is filed under: by its `sub`, or the fixed ID for none.
    pub fn target(&self, provider: Provider) -> AccountRef {
        AccountRef::new(provider, account_id(provider, self.subject.as_deref().unwrap_or("")))
    }
    fn record(&self) -> AccountRecord {
        AccountRecord { refresh_token: self.refresh_in_vault.clone(), client_id: self.client_id.clone(), epoch: random_secret(), label: self.label.clone(), needs_sign_in: false, sign_in_reason: None }
    }
}

/// Step 1 of the migration: the old entries, each with a verified vault read and then from the
/// fallback file. `None` when there is no old refresh token in either place. Any read error is an error.
pub fn legacy_entry(cfg: &Config, provider: Provider) -> Result<Option<LegacyEntry>> {
    let key = provider.legacy_key("refresh_token");
    let refresh_in_vault = cfg.vault_only_secret_checked(&key)?;
    let refresh_in_file = cfg.fallback_file_secret(&key)?.is_some();
    if refresh_in_vault.is_none() && !refresh_in_file {
        return Ok(None);
    }
    let field = |name: &str| -> Result<Option<String>> {
        let key = provider.legacy_key(name);
        Ok(match cfg.vault_only_secret_checked(&key)? {
            Some(v) => Some(v),
            None => cfg.fallback_file_secret(&key)?,
        })
    };
    Ok(Some(LegacyEntry {
        refresh_in_vault,
        refresh_in_file,
        subject: field("account_subject")?,
        client_id: field("client_id")?,
        label: field("account_label")?,
    }))
}

/// Tests only: per home and provider, the bundled client ID that home sees.
#[cfg(test)]
type BundledOverrides = HashMap<(std::path::PathBuf, Provider), Option<String>>;
#[cfg(test)]
static BUNDLED_OVERRIDE: LazyLock<Mutex<BundledOverrides>> = LazyLock::new(Default::default);

/// Tests only: the bundled client ID this home sees (`None` for a build without one).
#[cfg(test)]
pub(crate) fn set_test_bundled_client_id(cfg: &Config, provider: Provider, id: Option<&str>) {
    assert!(cfg.test_vault_enrolled(), "only an enrolled test home may override the bundled client ID");
    BUNDLED_OVERRIDE.lock().unwrap().insert((cfg.home.clone(), provider), id.map(str::to_string));
}

/// The public desktop client ID bundled at build time, if any.
pub fn bundled_client_id(cfg: &Config, provider: Provider) -> Option<String> {
    #[cfg(test)]
    if let Some(id) = BUNDLED_OVERRIDE.lock().unwrap().get(&(cfg.home.clone(), provider)) {
        return id.clone();
    }
    let _ = cfg;
    match provider {
        Provider::Google => option_env!("HERON_GOOGLE_OAUTH_CLIENT_ID"),
        Provider::Microsoft => option_env!("HERON_MICROSOFT_OAUTH_CLIENT_ID"),
    }
    .filter(|s| !s.is_empty())
    .map(str::to_string)
}

#[derive(Debug)]
pub struct Pending {
    pub provider: Provider,
    pub client_id: String,
    pub redirect_uri: String,
    pub verifier: String,
    pub issued_at: Instant,
    /// For Sign in again: the account the sign-in must renew.
    pub requested: Option<String>,
    /// File search only: its Google app's client secret, held no longer than the sign-in.
    client_secret: Option<Hidden>,
}

/// A secret that never prints.
struct Hidden(String);
impl std::fmt::Debug for Hidden {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("(hidden)")
    }
}

impl Pending {
    pub fn expired(&self) -> bool {
        self.issued_at.elapsed() > Duration::from_secs(600)
    }
}

fn oauth_http() -> Result<reqwest::Client> {
    Ok(reqwest::Client::builder()
        .timeout(Duration::from_secs(25))
        .redirect(reqwest::redirect::Policy::none())
        .build()?)
}
fn random_secret() -> String {
    format!("{}{}{}{}", uuid::Uuid::new_v4().simple(), uuid::Uuid::new_v4().simple(), uuid::Uuid::new_v4().simple(), uuid::Uuid::new_v4().simple())
}
fn challenge(verifier: &str) -> String {
    URL_SAFE_NO_PAD.encode(Sha256::digest(verifier.as_bytes()))
}

/// The authorization URL. With a `login_hint` (Sign in again, the address known) the provider
/// pre-selects that account; without one it shows its account chooser, so the browser never
/// quietly reuses whichever account it is signed in to.
pub fn begin(provider: Provider, client_id: &str, redirect_uri: &str, login_hint: Option<&str>) -> Result<(String, Pending, Url)> {
    let client_id = client_id.trim();
    if client_id.is_empty() || client_id.len() > 512 || client_id.contains('\n') || client_id.contains('\r') {
        bail!("Supply a valid public OAuth desktop application client ID.");
    }
    let callback = Url::parse(redirect_uri)?;
    if callback.scheme() != "http" || !matches!(callback.host_str(), Some("127.0.0.1" | "localhost"))
        || callback.port().is_none() || callback.path() != format!("/oauth/callback/{}", provider.name())
        || callback.query().is_some() || callback.fragment().is_some() {
        bail!("OAuth callbacks must use this app's loopback address.");
    }
    let login_hint = login_hint.map(str::trim).filter(|h| !h.is_empty() && h.len() <= 254 && !h.chars().any(char::is_control));
    let verifier = random_secret();
    let state = random_secret();
    let mut url = Url::parse(provider.authorize_url())?;
    {
        let mut q = url.query_pairs_mut();
        q.append_pair("client_id", client_id)
            .append_pair("response_type", "code")
            .append_pair("redirect_uri", redirect_uri)
            .append_pair("scope", provider.scopes())
            .append_pair("state", &state)
            .append_pair("code_challenge_method", "S256")
            .append_pair("code_challenge", &challenge(&verifier));
        match provider {
            Provider::Google => {
                q.append_pair("access_type", "offline")
                    .append_pair("prompt", if login_hint.is_some() { "consent" } else { "select_account consent" });
            }
            Provider::Microsoft => {
                q.append_pair("response_mode", "query");
                if login_hint.is_none() {
                    q.append_pair("prompt", "select_account");
                }
            }
        }
        if let Some(hint) = login_hint {
            q.append_pair("login_hint", hint);
        }
    }
    Ok((state, Pending {provider, client_id: client_id.to_string(), redirect_uri: redirect_uri.to_string(), verifier, issued_at: Instant::now(), requested: None, client_secret: None}, url))
}

/// Google's desktop-app client secret, bundled at compile time like the client ID. Google documents it as
/// not confidential for installed apps ("the client cannot keep the client_secret confidential") and its
/// token endpoint asks for it even with PKCE, so it is sent when the build has one.
fn bundled_google_secret() -> Option<&'static str> {
    option_env!("HERON_GOOGLE_OAUTH_CLIENT_SECRET").filter(|s| !s.is_empty())
}

/// The secret goes only to Google's token endpoint, and only with the client ID it belongs to:
/// the bundled one is never sent with an owner's own client ID, nor the owner's with the bundled one.
fn token_secret<'a>(provider: Provider, client_id: &str, bundled_id: Option<&str>, secret: Option<&'a str>) -> Option<&'a str> {
    (provider == Provider::Google && bundled_id == Some(client_id)).then_some(secret).flatten()
}

/// Form fields for the token endpoint, plus `client_secret` when `token_secret` says so.
fn token_fields<'a>(provider: Provider, fields: &[(&'a str, &'a str)], bundled_id: Option<&str>, secret: Option<&'a str>) -> Vec<(&'a str, &'a str)> {
    let mut out = fields.to_vec();
    let client_id = fields.iter().find(|(k, _)| *k == "client_id").map(|(_, v)| *v).unwrap_or_default();
    if let Some(secret) = token_secret(provider, client_id, bundled_id, secret) {
        out.push(("client_secret", secret));
    }
    out
}

/// What `TokenError::error` holds when Google says the client secret is missing. Google's own code for
/// that is only `invalid_request`.
const SECRET_MISSING: &str = "client_secret_missing";
const CLIENT_REFUSED: &str = "invalid_client";

/// The token endpoint refused a request. It holds only the HTTP status and a short code (the JSON
/// `error` value, or `SECRET_MISSING`), never any other text from the reply.
#[derive(Debug, Clone, PartialEq)]
pub struct TokenError {
    pub status: u16,
    pub error: Option<String>,
}
impl std::fmt::Display for TokenError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self.error.as_deref() {
            Some(SECRET_MISSING) => write!(f, "Google needs the client secret of the Google app Heron signs in with, and Heron doesn't have it. Add the client ID and secret in Settings › Connectors › Set up Google sign-in. (HTTP {})", self.status),
            Some(CLIENT_REFUSED) => write!(f, "The provider didn't accept the client ID or client secret of the app Heron signs in with. Check it in Settings › Connectors. (HTTP {})", self.status),
            Some(code) => write!(f, "The provider rejected the sign-in (HTTP {}). Reason given: {code}.", self.status),
            None => write!(f, "The provider rejected the sign-in (HTTP {}). Check the app registration, redirect URI and account permissions.", self.status),
        }
    }
}
impl std::error::Error for TokenError {}

/// How Heron reaches the provider: the network, or (tests only) a scripted fake.
#[derive(Clone)]
pub enum ProviderHttp {
    Live,
    #[cfg(test)]
    Fake(Arc<FakeProvider>),
}
impl ProviderHttp {
    async fn post_form(&self, url: &str, fields: &[(&str, &str)]) -> Result<(u16, Value)> {
        match self {
            ProviderHttp::Live => {
                let reply = oauth_http()?.post(url).form(fields).send().await
                    .context("OAuth token exchange could not reach the provider")?;
                let status = reply.status().as_u16();
                let data = if reply.status().is_success() {
                    reply.json().await.context("OAuth provider returned an invalid token response")?
                } else {
                    reply.json().await.unwrap_or(Value::Null)
                };
                Ok((status, data))
            }
            #[cfg(test)]
            ProviderHttp::Fake(fake) => fake.post(fields).await,
        }
    }

    async fn get(&self, token: &str, url: &str, params: &[(&str, &str)]) -> Result<(u16, Value)> {
        match self {
            ProviderHttp::Live => {
                static CLIENT: std::sync::OnceLock<reqwest::Client> = std::sync::OnceLock::new();
                let http = match CLIENT.get() {
                    Some(c) => c,
                    None => {
                        let built = oauth_http()?;
                        CLIENT.get_or_init(|| built)
                    }
                };
                let mut request = http.get(url).bearer_auth(token).query(params);
                if url.starts_with("https://graph.microsoft.com/") {
                    // Graph DateTimeTimeZone fields are otherwise returned in account-local time.
                    let prefer = if url.split('?').next().is_some_and(|path| path.ends_with("/messages/delta")) {
                        "odata.maxpagesize=100"
                    } else {
                        "outlook.timezone=\"UTC\""
                    };
                    request = request.header("Prefer", prefer);
                }
                let result = request.send().await?;
                let status = result.status().as_u16();
                if !result.status().is_success() {
                    let retry = result.headers().get(reqwest::header::RETRY_AFTER).and_then(|v| v.to_str().ok()).and_then(|value| {
                        value.parse::<i64>().ok().or_else(|| DateTime::parse_from_rfc2822(value).ok().map(|d| d.timestamp().saturating_sub(now_ts())))
                    });
                    let details = if matches!(status, 400 | 403 | 404) && result.content_length().is_some_and(|n| n <= 65_536) {
                        result.json::<Value>().await.unwrap_or(Value::Null)
                    } else {
                        Value::Null
                    };
                    let expired = details["error"]["code"].as_str().is_some_and(|v| v.eq_ignore_ascii_case("syncStateNotFound"));
                    let limited = matches!(details["error"]["errors"][0]["reason"].as_str(), Some("rateLimitExceeded" | "userRateLimitExceeded"));
                    return Ok((status, serde_json::json!({"expired": expired, "limited": limited, "retry_seconds": retry})));
                }
                Ok((status, result.json().await?))
            }
            #[cfg(test)]
            ProviderHttp::Fake(fake) => fake.get(token, url, params).await,
        }
    }
}

/// A scripted provider for tests: token replies keyed by the refresh token or code sent, API replies
/// keyed by (access token, URL), and holds that pause a call until the test releases it.
#[cfg(test)]
type ScriptedReplies = HashMap<(String, String), std::collections::VecDeque<(u16, Value)>>;

#[cfg(test)]
type FakeApiReplies = HashMap<(String, String), (u16, Value)>;

#[cfg(test)]
#[derive(Default)]
pub struct FakeProvider {
    pages: Mutex<ScriptedReplies>,
    requests: Mutex<Vec<(String, HashMap<String, String>)>>,
    tokens: Mutex<HashMap<String, (u16, Value)>>,
    apis: Mutex<FakeApiReplies>,
    holds: Mutex<HashMap<String, Arc<Hold>>>,
    /// Every token request, as its form fields.
    pub(crate) token_requests: Mutex<Vec<HashMap<String, String>>>,
}

/// A paused call: `reached` fires when the call arrives, and it waits for `release`.
#[cfg(test)]
#[derive(Default)]
pub(crate) struct Hold {
    pub(crate) reached: tokio::sync::Notify,
    pub(crate) release: tokio::sync::Notify,
}

#[cfg(test)]
impl FakeProvider {
    pub(crate) fn new() -> Arc<Self> {
        Arc::new(Self::default())
    }
    /// The reply to a token request that sends `key` as its refresh token or code.
    pub(crate) fn token(&self, key: &str, status: u16, reply: Value) {
        self.tokens.lock().unwrap().insert(key.into(), (status, reply));
    }
    /// The reply to a read of `url` with `access` (any other read gets `{}`).
    pub(crate) fn api(&self, access: &str, url: &str, reply: Value) {
        self.api_status(access, url, 200, reply)
    }
    pub(crate) fn api_status(&self, access: &str, url: &str, status: u16, reply: Value) {
        self.apis.lock().unwrap().insert((access.into(), url.into()), (status, reply));
    }
    /// Pause the next call that sends `key`: a token request by its refresh token or code, or a read
    /// by its access token.
    pub(crate) fn hold(&self, key: &str) -> Arc<Hold> {
        let hold = Arc::new(Hold::default());
        self.holds.lock().unwrap().insert(key.into(), hold.clone());
        hold
    }
    pub(crate) fn token_request_count(&self) -> usize {
        self.token_requests.lock().unwrap().len()
    }
    async fn wait_if_held(&self, key: &str) {
        let hold = self.holds.lock().unwrap().remove(key);
        if let Some(hold) = hold {
            hold.reached.notify_one();
            hold.release.notified().await;
        }
    }
    async fn post(&self, fields: &[(&str, &str)]) -> Result<(u16, Value)> {
        let sent: HashMap<String, String> = fields.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect();
        let key = sent.get("refresh_token").or_else(|| sent.get("code")).cloned().unwrap_or_default();
        self.token_requests.lock().unwrap().push(sent);
        self.wait_if_held(&key).await;
        let reply = self.tokens.lock().unwrap().get(&key).cloned();
        Ok(reply.unwrap_or((400, serde_json::json!({"error": "invalid_request"}))))
    }
    pub(crate) fn pages(&self, access: &str, url: &str, replies: Vec<(u16, Value)>) {
        self.pages.lock().unwrap().insert((access.to_string(), url.to_string()), replies.into());
    }

    pub(crate) fn requests_for(&self, url: &str) -> Vec<HashMap<String, String>> {
        self.requests.lock().unwrap().iter().filter(|(address, _)| address == url).map(|(_, params)| params.clone()).collect()
    }

    async fn get(&self, token: &str, url: &str, params: &[(&str, &str)]) -> Result<(u16, Value)> {
        self.requests.lock().unwrap().push((url.to_string(), params.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()));
        self.wait_if_held(token).await;
        self.wait_if_held(url).await;
        if let Some(reply) = self.pages.lock().unwrap().get_mut(&(token.to_string(), url.to_string())).and_then(|p| p.pop_front()) {
            return Ok(reply);
        }
        let reply = self.apis.lock().unwrap().get(&(token.to_string(), url.to_string())).cloned();
        Ok(reply.unwrap_or_else(|| (200, serde_json::json!({}))))
    }
}

async fn redeem(cfg: &Config, provider: Provider, http: &ProviderHttp, fields: &[(&str, &str)]) -> Result<Value> {
    let own = own_client::read(cfg, provider)?;
    let sent = match &own {
        Some(own) if fields.contains(&("client_id", own.client_id.as_str())) => token_fields(provider, fields, Some(&own.client_id), Some(&own.client_secret)),
        _ => token_fields(provider, fields, option_env!("HERON_GOOGLE_OAUTH_CLIENT_ID"), bundled_google_secret()),
    };
    let (status, data) = http.post_form(provider.token_url(), &sent).await?;
    if !(200..300).contains(&status) {
        // Only a short machine code is kept from the reply, never any description text. The one
        // description Heron recognises is Google's fixed sentence for a missing client secret.
        if provider == Provider::Google && data["error"] == "invalid_request"
            && data["error_description"].as_str().is_some_and(|d| d.trim_end_matches('.') == "client_secret is missing") {
            return Err(TokenError { status, error: Some(SECRET_MISSING.into()) }.into());
        }
        let error = data.get("error").and_then(Value::as_str)
            .filter(|e| e.len() <= 64 && e.bytes().all(|b| b.is_ascii_lowercase() || b == b'_'))
            .map(str::to_string);
        return Err(TokenError { status, error }.into());
    }
    if data.get("access_token").and_then(Value::as_str).filter(|x| !x.is_empty()).is_none() {
        bail!("OAuth provider did not return an access token.");
    }
    Ok(data)
}

/// Why a sign-in failed: a closed list of fixed messages, and `Other` for everything else. Only the
/// variant's own text is ever shown, never an error's source chain.
#[derive(Debug, Clone, PartialEq)]
pub enum SignInError {
    TokenRejected(TokenError),
    GoogleScopesMissing,
    GoogleConsentIncomplete,
    NoOfflineAccess,
    DifferentApp,
    /// The ID token names an issuer other than the provider that was asked.
    WrongIssuer,
    /// The ID token is expired, not yet valid, or its times contradict each other.
    InvalidIdToken,
    NoAccount,
    /// A Microsoft account listed under its `sub` alone, from before its tenant was recorded.
    LegacyIdentity,
    ExpiredCode,
    Cap(Provider),
    /// Sign in again finished as another account. Holds the requested account's label.
    DifferentAccount(Option<String>),
    Other,
}
impl SignInError {
    pub fn message(&self) -> String {
        match self {
            Self::TokenRejected(rejected) => rejected.to_string(),
            Self::GoogleScopesMissing => "Google did not report granted OAuth scopes. Reconnect and grant both Gmail and Calendar read access.".into(),
            Self::GoogleConsentIncomplete => "Google account consent was incomplete. Grant both Gmail and Calendar read-only access, then reconnect.".into(),
            Self::NoOfflineAccess => "No offline access was granted. Remove the existing app consent and connect again.".into(),
            Self::DifferentApp => "This sign-in was issued to a different app. Connect again.".into(),
            Self::NoAccount => "The provider did not say which account signed in. Connect again.".into(),
            Self::WrongIssuer => "The provider returned an ID token from an unexpected issuer. Connect again.".into(),
            Self::InvalidIdToken => "The provider returned an expired, not-yet-valid, or invalid ID token. Connect again.".into(),
            Self::LegacyIdentity => "This Microsoft connection has a legacy tenant-unqualified identity. Disconnect it first, then reconnect; Heron cannot safely infer its original tenant.".into(),
            Self::ExpiredCode => "OAuth authorization expired or returned an invalid code. Please reconnect.".into(),
            Self::Cap(provider) => cap_message(*provider),
            Self::DifferentAccount(label) => format!("You signed in as a different account. Choose {} in the account chooser.", label.as_deref().unwrap_or("the account you meant to sign in again")),
            Self::Other => GENERIC_FAILURE.into(),
        }
    }
}
impl std::fmt::Display for SignInError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message())
    }
}
impl std::error::Error for SignInError {}

pub fn cap_message(provider: Provider) -> String {
    format!("Heron can connect up to five {} accounts. Disconnect one to add another.", provider.label())
}

/// What a signed-out account says after the provider rejected its sign-in.
pub fn signed_out_message(provider: Provider) -> String {
    signed_out_message_for(provider, None)
}

/// Actionable sign-out message keyed by the non-secret failure code.
pub fn signed_out_message_for(provider: Provider, reason: Option<&str>) -> String {
    match (provider, reason) {
        (Provider::Google, Some(SECRET_MISSING)) => {
            "This Google account was signed in with a different Google app, or its client secret is missing. Save the Google app's client ID and secret in Settings › Connections, then sign in again. Nothing Heron learned from it is lost.".into()
        }
        (Provider::Google, Some("invalid_grant")) => {
            "Google's sign-in for this account ran out or was cancelled. If your Google app is in Testing mode, Google ends sign-ins after 7 days. Sign in again so Heron can keep reading it. Nothing Heron learned from it is lost.".into()
        }
        (_, Some("invalid_grant")) => {
            format!("{}'s sign-in for this account ran out or was cancelled. Sign in again so Heron can keep reading it. Nothing Heron learned from it is lost.", provider.label())
        }
        _ => format!("{} signed Heron out of this account. Sign in again so Heron can keep reading it. Nothing Heron learned from it is lost.", provider.label()),
    }
}

/// What a waiting sign-in says when a Disconnect of the same provider cancelled it.
pub fn cancelled_message(provider: Provider) -> String {
    format!("This sign-in was cancelled because a {} account was disconnected. Start the sign-in again.", provider.label())
}

/// The fixed message for a sign-in the provider stopped. Only the `error` value and, for Microsoft,
/// the `AADSTS` digits of `description` are read; the rest of the provider's text is discarded.
pub fn describe_failure(provider: Provider, error: Option<&str>, description: Option<&str>) -> String {
    static AADSTS: LazyLock<regex::Regex> = LazyLock::new(|| regex::Regex::new(r"AADSTS(\d{5,7})").unwrap());
    match provider {
        Provider::Google => match error {
            Some("access_denied") => "Google stopped the sign-in. You may have declined access, or this address isn't on Heron's test-user list yet.".into(),
            Some("admin_policy_enforced") => "Your organisation's Google admin doesn't allow Heron. An admin can mark Heron as trusted in the Google Admin console, under Security › Access and data control › API controls.".into(),
            Some("org_internal") => "Heron's Google sign-in is set up to accept accounts from one organisation only.".into(),
            _ => GENERIC_FAILURE.into(),
        },
        Provider::Microsoft => {
            let code = description.and_then(|d| AADSTS.captures(d)).map(|c| c[1].to_string());
            match code.as_deref() {
                Some(n @ ("65001" | "90093" | "90094" | "900941")) => format!("Your organisation needs an admin to approve Heron before this account can sign in (Microsoft code AADSTS{n})."),
                Some("65004") => "You didn't allow access.".into(),
                Some(n) => format!("Microsoft stopped the sign-in (code AADSTS{n})."),
                None if error == Some("access_denied") => "You didn't allow access.".into(),
                None => GENERIC_FAILURE.into(),
            }
        }
    }
}

/// How a sign-in was admitted.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Admission {
    /// A new account, now listed.
    Added,
    /// An account already listed: its sign-in was replaced, its items and memories kept.
    Renewed,
}

/// A finished sign-in.
#[derive(Clone, Debug, PartialEq)]
pub struct SignInResult {
    pub account: AccountRef,
    pub label: Option<String>,
    pub outcome: Admission,
}

/// The admission table. `requested_differs`: a Sign in again finished as another account.
/// `listed`: the account that signed in is listed. `count`: how many accounts are listed.
fn admit(provider: Provider, requested_label: Option<&str>, requested_differs: bool, listed: bool, count: usize) -> Result<Admission, SignInError> {
    if requested_differs {
        Err(SignInError::DifferentAccount(requested_label.map(str::to_string)))
    } else if listed {
        Ok(Admission::Renewed)
    } else if count >= MAX_ACCOUNTS_PER_PROVIDER {
        Err(SignInError::Cap(provider))
    } else {
        Ok(Admission::Added)
    }
}

pub async fn finish(cfg: &Config, pending: Pending, code: &str) -> Result<SignInResult, SignInError> {
    finish_with(cfg, &ProviderHttp::Live, pending, code).await
}

pub async fn finish_with(cfg: &Config, http: &ProviderHttp, pending: Pending, code: &str) -> Result<SignInResult, SignInError> {
    if pending.expired() || code.len() > 4096 || code.is_empty() {
        return Err(SignInError::ExpiredCode);
    }
    let token = redeem(cfg, pending.provider, http, &[
        ("client_id", &pending.client_id), ("code", code), ("code_verifier", &pending.verifier),
        ("redirect_uri", &pending.redirect_uri), ("grant_type", "authorization_code"),
    ]).await.map_err(|e| match e.downcast_ref::<TokenError>() {
        Some(rejected) => SignInError::TokenRejected(rejected.clone()),
        None => {
            eprintln!("HERON OAuth: the {} token exchange failed: {e:#}", pending.provider.name());
            SignInError::Other
        }
    })?;
    install(cfg, pending.provider, &pending.client_id, &token, pending.requested.as_deref())
}

/// Who signed in, from the ID token the token endpoint returned over TLS (OpenID Connect Core
/// 3.1.3.7 allows skipping the signature check then). It must have been issued to this app.
fn account_subject(provider: Provider, client_id: &str, token: &Value) -> Result<String, SignInError> {
    let payload = token.get("id_token").and_then(Value::as_str)
        .and_then(|jwt| jwt.split('.').nth(1)).ok_or(SignInError::NoAccount)?;
    let bytes = URL_SAFE_NO_PAD.decode(payload.trim_end_matches('=')).map_err(|_| SignInError::NoAccount)?;
    let claims: Value = serde_json::from_slice(&bytes).map_err(|_| SignInError::NoAccount)?;

    // The token endpoint is reached over authenticated TLS, which lets this
    // public client rely on TLS for issuer authentication instead of fetching
    // signing keys. OIDC still requires validating the issuer, audience and
    // expiration claims before using the subject to bind a stored account.
    let issuer = claims.get("iss").and_then(Value::as_str).unwrap_or_default();
    let issuer_valid = match provider {
        Provider::Google => matches!(issuer, "https://accounts.google.com" | "accounts.google.com"),
        Provider::Microsoft => {
            let tenant = claims.get("tid").and_then(Value::as_str).unwrap_or_default();
            let parsed = Url::parse(issuer);
            let segments = parsed.as_ref().ok()
                .and_then(Url::path_segments)
                .map(|parts| parts.collect::<Vec<_>>())
                .unwrap_or_default();
            uuid::Uuid::parse_str(tenant).is_ok()
                && parsed.as_ref().is_ok_and(|url| {
                    url.scheme() == "https"
                        && url.host_str() == Some("login.microsoftonline.com")
                        && url.port().is_none()
                        && url.username().is_empty()
                        && url.password().is_none()
                        && url.query().is_none()
                        && url.fragment().is_none()
                })
                && segments.len() == 2
                && segments[0].eq_ignore_ascii_case(tenant)
                && segments[1] == "v2.0"
        }
    };
    if !issuer_valid {
        return Err(SignInError::WrongIssuer);
    }

    let for_us = match claims.get("aud") {
        Some(Value::String(aud)) => aud == client_id,
        // This client trusts no additional audience. Reject multi-audience
        // tokens rather than accepting an untrusted audience beside our ID.
        Some(Value::Array(auds)) => auds.len() == 1 && auds[0].as_str() == Some(client_id),
        _ => false,
    };
    if !for_us || claims.get("azp").is_some_and(|azp| azp.as_str() != Some(client_id)) {
        return Err(SignInError::DifferentApp);
    }

    let now = Utc::now().timestamp();
    let exp = claims.get("exp").and_then(Value::as_i64).ok_or(SignInError::NoAccount)?;
    let iat = claims.get("iat").and_then(Value::as_i64).ok_or(SignInError::NoAccount)?;
    let nbf = claims.get("nbf")
        .map(|value| value.as_i64().ok_or(SignInError::NoAccount))
        .transpose()?;
    if exp <= now
        || exp <= iat
        || iat > now.saturating_add(300)
        || nbf.is_some_and(|not_before| not_before > now.saturating_add(60) || not_before >= exp)
    {
        return Err(SignInError::InvalidIdToken);
    }

    let subject = claims["sub"].as_str()
        .filter(|sub| !sub.is_empty() && sub.len() <= 255)
        .ok_or(SignInError::NoAccount)?;
    match provider {
        // Google's issuer is global and stable; preserve existing Google
        // subject keys so existing Google connections do not need migration.
        Provider::Google => Ok(subject.to_string()),
        // Microsoft uses tenant-specific issuers. OIDC sub is only unique
        // within its issuer, so the account is keyed by the validated issuer and the subject.
        Provider::Microsoft => {
            let tenant = claims.get("tid").and_then(Value::as_str).ok_or(SignInError::NoAccount)?;
            let tenant = uuid::Uuid::parse_str(tenant).map_err(|_| SignInError::NoAccount)?;
            Ok(format!("{MICROSOFT_SUBJECT_PREFIX}{tenant}/v2.0:{subject}"))
        }
    }
}

/// The address to show for the account (not secret): the ID token's `email`, or Microsoft's
/// `preferred_username`. It is a label only; which account signed in is decided by `sub`.
fn account_label(token: &Value) -> Option<String> {
    let payload = token.get("id_token").and_then(Value::as_str).and_then(|jwt| jwt.split('.').nth(1))?;
    let claims: Value = serde_json::from_slice(&URL_SAFE_NO_PAD.decode(payload.trim_end_matches('=')).ok()?).ok()?;
    ["email", "preferred_username"].iter().filter_map(|k| claims[*k].as_str())
        .map(str::trim).find(|s| !s.is_empty() && s.len() <= 254 && !s.chars().any(char::is_control)).map(str::to_string)
}

fn vault_failure(provider: Provider, e: anyhow::Error) -> SignInError {
    eprintln!("HERON OAuth: a {} sign-in could not be saved: {e:#}", provider.name());
    SignInError::Other
}

/// Admit the account that signed in and write its record, by the admission table, under
/// `SOURCE_WRITES`. It writes only that account's record and, for a new account, the registry.
pub(crate) fn install(cfg: &Config, provider: Provider, client_id: &str, token: &Value, requested: Option<&str>) -> Result<SignInResult, SignInError> {
    if provider == Provider::Google {
        // Google allows granular consent. A token with Gmail but without
        // Calendar would otherwise look connected while every sync fails.
        // Never install an unusable, partially authorized connection.
        let granted = token.get("scope").and_then(Value::as_str).ok_or(SignInError::GoogleScopesMissing)?;
        let granted: std::collections::HashSet<&str> = granted.split_whitespace().collect();
        let required = [
            "https://www.googleapis.com/auth/gmail.readonly",
            "https://www.googleapis.com/auth/calendar.readonly",
        ];
        if required.iter().any(|scope| !granted.contains(scope)) {
            return Err(SignInError::GoogleConsentIncomplete);
        }
    }
    let refresh = token.get("refresh_token").and_then(Value::as_str)
        .filter(|s| !s.is_empty()).ok_or(SignInError::NoOfflineAccess)?;
    let subject = account_subject(provider, client_id, token)?;
    let account = AccountRef::new(provider, account_id(provider, &subject));
    let label = account_label(token);
    let _guard = source_writes();
    let registry = read_registry(cfg, provider).map_err(|e| vault_failure(provider, e))?;
    // An account connected before Heron tied a Microsoft identity to its tenant is filed under its
    // bare `sub`. Heron cannot safely infer that account's tenant, so this sign-in is neither a
    // renewal of it nor a second account beside it: the owner disconnects it first.
    if let Some(bare) = bare_microsoft_subject(&subject) {
        let old = AccountRef::new(provider, account_id(provider, bare));
        let pending = legacy_entry(cfg, provider).map_err(|e| vault_failure(provider, e))?
            .is_some_and(|legacy| legacy.target(provider) == old);
        if pending || registry.contains(&old.id) {
            return Err(SignInError::LegacyIdentity);
        }
    }
    let requested_differs = requested.is_some_and(|r| r != account.id);
    let requested_label = match requested.filter(|_| requested_differs) {
        Some(r) => read_record(cfg, &AccountRef::new(provider, r)).map_err(|e| vault_failure(provider, e))?.and_then(|rec| rec.label),
        None => None,
    };
    let listed = registry.contains(&account.id);
    let outcome = admit(provider, requested_label.as_deref(), requested_differs, listed, registry.len())?;
    let label = match (label, outcome) {
        (Some(label), _) => Some(label),
        // The new ID token has no label: a renewal keeps the old one.
        (None, Admission::Renewed) => read_record(cfg, &account).map_err(|e| vault_failure(provider, e))?.and_then(|r| r.label),
        (None, Admission::Added) => None,
    };
    let record = AccountRecord { refresh_token: Some(refresh.to_string()), client_id: Some(client_id.to_string()), epoch: random_secret(), label: label.clone(), needs_sign_in: false, sign_in_reason: None };
    if outcome == Admission::Added {
        // The registry first: a failed record write then leaves a signed-out row with a Disconnect
        // button, never a live token that nothing lists.
        registry_add(cfg, &account).map_err(|e| vault_failure(provider, e))?;
    }
    write_record(cfg, &account, &record).map_err(|e| vault_failure(provider, e))?;
    Ok(SignInResult { account, label, outcome })
}

/// An access token for the account, and the epoch it was issued under. A rotated refresh token is
/// saved only if the record is unchanged. A refresh the provider rejects with `invalid_grant` signs
/// the account out, but only if the record still holds the rejected token and the same epoch.
async fn access_token_with_generation(app: &App, http: &ProviderHttp, account: &AccountRef) -> Result<(String, String)> {
    let cfg = &app.cfg();
    let provider = account.provider;
    let stored = read_record(cfg, account)?;
    let Some(record) = stored.as_ref().filter(|r| r.connected()).cloned() else {
        if let Some(reason) = stored.as_ref().and_then(|r| r.sign_in_reason.as_deref()) {
            bail!("{}", signed_out_message_for(provider, Some(reason)));
        }
        bail!("This {} account is signed out. Sign in again so Heron can keep reading it.", provider.label());
    };
    let (client_id, refresh, epoch) = (record.client_id.unwrap_or_default(), record.refresh_token.unwrap_or_default(), record.epoch);
    let reply = redeem(cfg, provider, http, &[
        ("client_id", &client_id), ("refresh_token", &refresh), ("grant_type", "refresh_token"),
    ]).await;
    let token = match reply {
        Ok(token) => token,
        Err(e) => {
            let refused = e.downcast_ref::<TokenError>().filter(|t| t.status == 400).and_then(|t| t.error.as_deref());
            // A token belongs to the Google app that issued it. When the owner has set up another
            // app since, only a new sign-in helps.
            let replaced = refused == Some(SECRET_MISSING) && own_client::read(cfg, provider)?.is_some();
            let expired = refused == Some("invalid_grant") || replaced;
            if !expired {
                return Err(e);
            }
            let reason = if replaced { SECRET_MISSING } else { "invalid_grant" };
            eprintln!("HERON OAuth: {} account {} marked signed out (reason: {reason}).", provider.name(), account.id);
            let _guard = source_writes();
            if let Some(mut current) = read_record(cfg, account)? {
                if current.refresh_token.as_deref() == Some(refresh.as_str()) && current.epoch == epoch {
                    app.search_access.revoke(account);
                    current.needs_sign_in = true;
                    current.sign_in_reason = Some(reason.to_string());
                    write_record(cfg, account, &current)?;
                }
            }
            bail!("{}", signed_out_message_for(provider, Some(reason)));
        }
    };
    // Disconnect or a new sign-in may occur during this network request. Never resurrect a revoked
    // account by saving a rotated refresh token after it.
    let _guard = source_writes();
    let current = read_record(cfg, account)?
        .filter(|c| c.connected() && c.refresh_token.as_deref() == Some(refresh.as_str()) && c.epoch == epoch);
    let Some(mut current) = current else {
        bail!("Account was disconnected or changed while renewing access.");
    };
    if let Some(next) = token.get("refresh_token").and_then(Value::as_str).filter(|s| !s.is_empty() && *s != refresh) {
        current.refresh_token = Some(next.to_string());
        write_record(cfg, account, &current)?;
    }
    Ok((token["access_token"].as_str().unwrap_or_default().to_string(), epoch))
}

/// Clear sources' items and memories. Returns (items, memories).
fn clear_sources(app: &App, sources: &[&str]) -> Result<(usize, usize)> {
    let (mut items, mut memories) = (0, 0);
    for source in sources {
        items += app.store.clear_knowledge(source)?;
        memories += app.store.delete_memories_by_source(source)?;
    }
    Ok((items, memories))
}

/// Disconnect one account: delete its record (so nothing in progress for it can commit), its items
/// and memories, and its registry entry. When it is the target of an incomplete upgrade, the old
/// entries and bare-named rows go too, so the account can't come back at the next start.
/// If a step after the first fails, the account stays listed and signed out, and a retry finishes.
pub fn disconnect(app: &App, account: &AccountRef) -> Result<(usize, usize)> {
    let _guard = source_writes();
    let cfg = app.cfg();
    app.search_access.revoke(account);
    let legacy = legacy_entry(&cfg, account.provider);
    // Old entries that cannot be read may be this account's.
    let upgrading = legacy.as_ref().map_or(true, |l| l.as_ref().is_some_and(|l| l.target(account.provider) == *account));
    if upgrading {
        // The upgrade writes a record where there is none, and never over one. A signed-out one
        // holds the place until the old entries are gone.
        let label = read_record(&cfg, account).ok().flatten().and_then(|r| r.label);
        write_record(&cfg, account, &AccountRecord { refresh_token: None, client_id: None, epoch: random_secret(), label, needs_sign_in: true, sign_in_reason: None })?;
    } else {
        cfg.delete_vault_only_secret(&account.record_key())?;
    }
    let (mut items, mut memories) = clear_sources(app, &[&account.mail_source(), &account.calendar_source()])?;
    crate::followups::forget_origin(&app.store, &account.mail_source())?;
    crate::money::forget_origin(&app.store, &account.mail_source())?;
    legacy?;
    if upgrading {
        let (i, m) = remove_old_data(app, account.provider)?;
        items += i;
        memories += m;
        cfg.delete_vault_only_secret(&account.record_key())?;
    }
    registry_remove(&cfg, account)?;
    Ok((items, memories))
}

/// `DELETE /api/oauth/{p}` with no account listed: remove what is left from before the upgrade.
pub fn disconnect_old_data(app: &App, provider: Provider) -> Result<(usize, usize)> {
    let _guard = source_writes();
    remove_old_data(app, provider)
}

/// The bare-named rows, the old entries and the migration target's own sources. The caller holds
/// `SOURCE_WRITES`.
fn remove_old_data(app: &App, provider: Provider) -> Result<(usize, usize)> {
    let cfg = app.cfg();
    let legacy = legacy_entry(&cfg, provider)?;
    let (mut items, mut memories) = clear_sources(app, &[provider.mail_base(), provider.calendar_base()])?;
    if let Some(legacy) = &legacy {
        let target = legacy.target(provider);
        let (i, m) = clear_sources(app, &[&target.mail_source(), &target.calendar_source()])?;
        items += i;
        memories += m;
        delete_legacy_token(&cfg, provider)?;
        clear_legacy_fields(&cfg, provider);
    }
    Ok((items, memories))
}

fn delete_legacy_token(cfg: &Config, provider: Provider) -> Result<()> {
    let key = provider.legacy_key("refresh_token");
    cfg.delete_vault_only_secret(&key)?;
    if cfg.fallback_file_secret(&key)?.is_some() {
        // A token saved before the verified vault existed lives in the fallback file.
        cfg.store_secret(&key, "")?;
    }
    Ok(())
}

/// Best effort: none of them is secret, and with the old token gone nothing reads them.
fn clear_legacy_fields(cfg: &Config, provider: Provider) {
    for leftover in ["account_epoch", "account_subject", "client_id", "account_label"] {
        if let Err(err) = cfg.store_secret(&provider.legacy_key(leftover), "") {
            eprintln!("HERON OAuth: the old {} {leftover} could not be cleared: {err:#}", provider.name());
        }
    }
}

enum MigrationStop {
    /// The backup failed: no provider is migrated this time.
    Backup(anyhow::Error),
    Step(anyhow::Error),
}

/// Move the single account of the old layout into a per-account record, once, when this Heron first
/// owns background work. Each step can be repeated; deleting the old token is the commit point.
/// Failures are logged and retried at the next start.
pub fn migrate_legacy_accounts(app: &App) {
    let mut backed_up = false;
    for provider in Provider::ALL {
        match migrate_provider(app, provider, &mut backed_up) {
            Ok(()) => {}
            Err(MigrationStop::Backup(e)) => {
                eprintln!("HERON OAuth: the account upgrade could not back up the database first, so it did not start; it will be retried at the next start: {e:#}");
                return;
            }
            Err(MigrationStop::Step(e)) => {
                eprintln!("HERON OAuth: the {} account upgrade stopped and will be retried at the next start: {e:#}", provider.name());
            }
        }
    }
}

fn migrate_provider(app: &App, provider: Provider, backed_up: &mut bool) -> Result<(), MigrationStop> {
    let _guard = source_writes();
    let cfg = app.cfg();
    // 1. The old entries. A read error stops here, so an unreadable `sub` never files the
    //    account under the wrong ID.
    let Some(legacy) = legacy_entry(&cfg, provider).map_err(MigrationStop::Step)? else { return Ok(()) };
    // 2. One backup, before the first change.
    if !*backed_up {
        app.store.backup_before_multi_account().map_err(MigrationStop::Backup)?;
        *backed_up = true;
    }
    // With no vault, neither the registry nor a record can be written: leave everything as it is.
    if !cfg.vault_available() {
        return Ok(());
    }
    let step = |r: Result<()>| r.map_err(MigrationStop::Step);
    let account = legacy.target(provider);
    // 3. The rename, all or nothing. A record exists only after it, so nothing syncs bare rows.
    step(app.store.rename_sources(&[
        (provider.mail_base(), &account.mail_source()),
        (provider.calendar_base(), &account.calendar_source()),
    ]).map(|_| ()))?;
    // 4. List it (registry before record, as for a new account).
    step(registry_add(&cfg, &account))?;
    // 5. Its record, unless an earlier run wrote one: never overwritten.
    if matches!(read_stored(&cfg, &account).map_err(MigrationStop::Step)?, Stored::Missing) {
        step(write_record(&cfg, &account, &legacy.record()))?;
    }
    // 6. The commit point.
    step(delete_legacy_token(&cfg, provider))?;
    // 7. The rest.
    clear_legacy_fields(&cfg, provider);
    Ok(())
}

async fn get_json(http: &ProviderHttp, token: &str, url: &str, params: &[(&str, &str)]) -> Result<Value> {
    let (status, value) = http.get(token, url, params).await?;
    if !(200..300).contains(&status) {
        bail!("Read-only account sync failed (HTTP {status}). The token may be expired or its scopes insufficient.");
    }
    Ok(value)
}

fn parse_time(s: &str) -> i64 {
    DateTime::parse_from_rfc3339(s).map(|d| d.timestamp()).or_else(|_| {
        chrono::NaiveDateTime::parse_from_str(s, "%Y-%m-%dT%H:%M:%S%.f")
            .map(|d| d.and_utc().timestamp())
    }).or_else(|_| {
        NaiveDate::parse_from_str(s, "%Y-%m-%d")
            .map(|d| d.and_hms_opt(0, 0, 0).unwrap().and_utc().timestamp())
    }).unwrap_or_else(|_| now_ts())
}

#[derive(Clone, Serialize, Deserialize)]
struct Record {
    id: String,
    title: String,
    body: String,
    timestamp: i64,
}
fn string(v: &Value, key: &str) -> String {
    v.get(key).and_then(Value::as_str).unwrap_or_default().to_string()
}
pub(crate) const GMAIL_MESSAGES: &str = "https://gmail.googleapis.com/gmail/v1/users/me/messages";
pub(crate) const GOOGLE_EVENTS: &str = "https://www.googleapis.com/calendar/v3/calendars/primary/events";
pub(crate) mod own_client;
pub(crate) mod mail_sync;
mod calendar;

#[derive(Debug)]
struct PageError {
    status: u16,
    message: &'static str,
}

impl std::fmt::Display for PageError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "{} (HTTP {}).", self.message, self.status)
    }
}

impl std::error::Error for PageError {}

struct ReadSession<'a> {
    app: &'a App,
    account: &'a AccountRef,
    http: &'a ProviderHttp,
    token: &'a str,
    epoch: &'a str,
}

impl ReadSession<'_> {
    fn generation(&self) -> String {
        crate::util::sha256_hex(self.epoch.as_bytes())
    }

    fn current(&self) -> Result<MutexGuard<'static, ()>> {
        let guard = source_writes();
        let current = read_record(&self.app.cfg(), self.account)?;
        if !current.is_some_and(|r| r.epoch == self.epoch && r.connected()) {
            bail!("Account was disconnected or changed while the sync was running.");
        }
        Ok(guard)
    }

    async fn get(&self, url: &str, params: &[(&str, &str)]) -> Result<(u16, Value)> {
        drop(self.current()?);
        let reply = self.http.get(self.token, url, params).await
            .map_err(|_| anyhow::anyhow!("Unable to read the account. Refresh to try again."))?;
        drop(self.current()?);
        let retry = reply.1["retry_seconds"].as_i64();
        let server_delay = (500..600).contains(&reply.0) && retry.is_some();
        if matches!(reply.0, 429 | 503) || reply.1["limited"] == true || server_delay {
            return Err(mail_sync::Throttled(retry).into());
        }
        Ok(reply)
    }

    async fn page(&self, url: &str, params: &[(&str, &str)]) -> Result<Value> {
        let (status, value) = self.get(url, params).await?;
        if status != 200 {
            bail!(PageError { status, message: "Account refresh failed" });
        }
        Ok(value)
    }
}

pub(crate) mod cloud;
mod sent;
pub(crate) use sent::{answered, sent, Sent};
mod bills;
pub(crate) use bills::bills;
mod statements;
pub(crate) use statements::{files, mail_with_files};

fn sync_lock(account: &AccountRef) -> Arc<tokio::sync::Mutex<()>> {
    SYNC_LOCKS.lock().unwrap_or_else(|e| e.into_inner()).entry(account.lock_key()).or_default().clone()
}

/// Refresh one account's two read-only sources. Read everything before replacing saved results,
/// so a failed API request does not erase the previous offline index.
pub async fn sync(app: &App, account: &AccountRef) -> Result<(usize, usize)> {
    sync_with(app, &ProviderHttp::Live, account).await
}

pub async fn sync_with(app: &App, http: &ProviderHttp, account: &AccountRef) -> Result<(usize, usize)> {
    // Keep this account's token stable until its fetched data is committed: a second sync of
    // the same account must not rotate the refresh token during this network request.
    let lock = sync_lock(account);
    let _sync_guard = lock.lock().await;
    let mut mail = mail_sync::begin(app, account)?;
    let mut mail_read = false;
    let result = sync_pages(app, http, account, &mut mail, &mut mail_read).await;
    if let (Err(error), false) = (&result, mail_read) {
        mail_sync::pause(app, account, &mail, error);
    }
    result
}

async fn sync_pages(app: &App, http: &ProviderHttp, account: &AccountRef, mail: &mut mail_sync::State, mail_read: &mut bool) -> Result<(usize, usize)> {
    // Bind the fetched data to the epoch that issued this access token. A disconnect or a new
    // sign-in during the fetch must never write old data into the account's sources.
    let (token, epoch_at_start) = access_token_with_generation(app, http, account).await?;
    let session = ReadSession { app, http, account, token: &token, epoch: &epoch_at_start };
    let email = match mail_sync::read(&session, mail).await {
        Err(error) if error.downcast_ref::<PageError>().is_some_and(|e| (500..600).contains(&e.status)) => {
            if let Err(calendar) = sync_calendar(&session).await {
                let message = format!("{error} Calendar refresh also failed. {calendar}");
                return Err(error.context(message));
            }
            return Err(error);
        }
        result => result?,
    };
    {
        let _guard = session.current()?;
        let mail_rows = email.as_deref().map(rows);
        mail_sync::commit(&session, mail, mail_rows.as_deref())?;
    // Smart triage reads who sent each mail. These APIs give no authentication results here, so
    // DMARC stays unknown.
        for rec in email.iter().flatten() {
            let sender = crate::mail::sender_address(crate::brief::mail_from(&rec.body));
            app.store.set_mail_auth(&account.mail_source(), &rec.id, sender.as_deref(), None)?;
        }
    }
    *mail_read = true;
    sync_calendar(&session).await
}

fn rows(items: &[Record]) -> Vec<(String, String, String, i64)> {
    items.iter().map(|rec| (rec.id.clone(), rec.title.clone(), rec.body.clone(), rec.timestamp)).collect()
}

async fn sync_calendar(session: &ReadSession<'_>) -> Result<(usize, usize)> {
    let (app, account) = (session.app, session.account);
    let calendar = calendar::read(session).await?;
    let _guard = session.current()?;
    crate::brief::calendar_changes::save(
        &app.store, &account.calendar_source(), &rows(&calendar.records), calendar.complete, calendar.reset, calendar.cursor,
    )?;
    Ok((app.store.knowledge_count(&account.mail_source()).max(0) as usize, calendar.records.len()))
}

/// Tests only: the tenant in [`test_id_claims`] for Microsoft.
#[cfg(test)]
pub(crate) const TEST_TENANT: &str = "11111111-2222-3333-4444-555555555555";

/// Tests only: ID-token claims that pass every sign-in check, for `subject` of `provider`.
#[cfg(test)]
pub(crate) fn test_id_claims(provider: Provider, client_id: &str, subject: &str) -> Value {
    let now = Utc::now().timestamp();
    let mut claims = serde_json::json!({"aud": client_id, "sub": subject, "iat": now, "exp": now + 3600});
    match provider {
        Provider::Google => claims["iss"] = serde_json::json!("https://accounts.google.com"),
        Provider::Microsoft => {
            claims["tid"] = serde_json::json!(TEST_TENANT);
            claims["iss"] = serde_json::json!(format!("https://login.microsoftonline.com/{TEST_TENANT}/v2.0"));
        }
    }
    claims
}

#[cfg(test)]
mod tests;

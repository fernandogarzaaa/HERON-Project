//! Model accounts: more than one model at the same time, each with its own login.
//!
//! An account is a provider, a model, and how Heron signs in to it: an API key saved for that account
//! alone, or the provider's own CLI on the owner's subscription. A saved agent can name an account,
//! and its turns then run on that account instead of the model in Settings (`Agent::run_turn`).
//!
//! The list lives in heron.db (`model_accounts`) and never holds a key. A key is kept where Heron
//! keeps its others, together with the host it was saved for: pointing the account at another server
//! makes the key unusable until the owner enters it again. An account never falls back to a key from
//! the environment or to the key in Settings.

use crate::cli_llm::{spec_for, CliSpec};
use crate::config::Config;
use crate::llm::Llm;
use crate::store::Store;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::path::PathBuf;
use std::sync::Arc;

pub(crate) const KEY: &str = "model_accounts";
const MAX_ACCOUNTS: usize = 24;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Account {
    /// Random, never reused, so a new account cannot pick up a removed one's key.
    pub id: String,
    pub name: String,
    /// `http` (OpenAI-compatible), `anthropic`, or a CLI provider's id.
    pub provider: String,
    /// Empty only for a CLI: the subscription's own default.
    #[serde(default)]
    pub model: String,
    /// Empty for a CLI.
    #[serde(default)]
    pub base_url: String,
    /// The CLI signs in to a folder of its own under Heron's home, so two accounts of one provider
    /// do not share a login. Off: the login already on this computer.
    #[serde(default)]
    pub separate_login: bool,
    /// A key was saved. Kept here so listing accounts does not open the keychain.
    #[serde(default)]
    pub has_key: bool,
}

impl Account {
    pub fn is_cli(&self) -> bool {
        spec_for(&self.provider).is_some()
    }
}

/// A ready-made API-key provider for the add screen.
pub struct Preset {
    pub id: &'static str,
    pub name: &'static str,
    pub provider: &'static str,
    pub base_url: &'static str,
    /// Where the owner makes a key. Empty: none is needed.
    pub key_page: &'static str,
    /// What an account made from a key alone is called.
    pub short: &'static str,
    /// How this provider's keys begin, where that names it for certain.
    pub key_starts: &'static [&'static str],
    /// The models to start with, best first. Good at the work for a middling price: the owner pays by use.
    pub first_choice: &'static [&'static str],
}

pub const PRESETS: &[Preset] = &[
    Preset { id: "anthropic", name: "Claude (Anthropic API key)", provider: "anthropic", base_url: "https://api.anthropic.com", key_page: "https://console.anthropic.com/settings/keys", short: "Claude", key_starts: &["sk-ant-api"], first_choice: &["claude-sonnet-5-6", "claude-sonnet-5-5", "claude-opus-5-6", "claude-haiku-5-5"] },
    Preset { id: "openai", name: "ChatGPT models (OpenAI API key)", provider: "http", base_url: "https://api.openai.com/v1", key_page: "https://platform.openai.com/api-keys", short: "ChatGPT", key_starts: &["sk-proj-", "sk-svcacct-"], first_choice: &["gpt-6.2-sol", "gpt-6.1-sol", "gpt-6-sol", "gpt-5.6-terra"] },
    Preset { id: "gemini", name: "Gemini (Google AI Studio key)", provider: "http", base_url: "https://generativelanguage.googleapis.com/v1beta/openai", key_page: "https://aistudio.google.com/apikey", short: "Gemini", key_starts: &["AIza"], first_choice: &["gemini-4-hydrogen", "gemini-helium", "gemini-3.8-flash", "gemini-4-neon"] },
    Preset { id: "openrouter", name: "OpenRouter", provider: "http", base_url: "https://openrouter.ai/api/v1", key_page: "https://openrouter.ai/keys", short: "OpenRouter", key_starts: &["sk-or-"], first_choice: &["anthropic/claude-sonnet-5.6", "anthropic/claude-sonnet-5.5", "openai/gpt-6.2-sol"] },
    Preset { id: "groq", name: "Groq", provider: "http", base_url: "https://api.groq.com/openai/v1", key_page: "https://console.groq.com/keys", short: "Groq", key_starts: &["gsk_"], first_choice: &["openai/gpt-oss-120b"] },
    Preset { id: "mistral", name: "Mistral", provider: "http", base_url: "https://api.mistral.ai/v1", key_page: "https://console.mistral.ai/api-keys", short: "Mistral", key_starts: &[], first_choice: &["mistral-large-latest", "mistral-medium-latest"] },
    Preset { id: "xai", name: "Grok (xAI API key)", provider: "http", base_url: "https://api.x.ai/v1", key_page: "https://console.x.ai", short: "Grok", key_starts: &["xai-"], first_choice: &[] },
    Preset { id: "deepseek", name: "DeepSeek", provider: "http", base_url: "https://api.deepseek.com/v1", key_page: "https://platform.deepseek.com/api_keys", short: "DeepSeek", key_starts: &[], first_choice: &["deepseek-chat"] },
    Preset { id: "ollama", name: "Ollama (this computer)", provider: "http", base_url: "http://localhost:11434/v1", key_page: "", short: "", key_starts: &[], first_choice: &[] },
    Preset { id: "lmstudio", name: "LM Studio (this computer)", provider: "http", base_url: "http://localhost:1234/v1", key_page: "", short: "", key_starts: &[], first_choice: &[] },
];

/// Model names to offer for a CLI, which cannot list its own. Any other name can be typed.
pub fn suggested_models(provider: &str) -> &'static [&'static str] {
    match provider {
        "claude-cli" => &["claude-fable-5-2", "claude-opus-5-6", "claude-sonnet-5-6", "claude-haiku-5-5"],
        "codex-cli" => &["gpt-6.3-astra", "gpt-6-astra", "gpt-5.6-sol", "gpt-5.6-terra"],
        _ => &[],
    }
}

/// The companies whose AI may read what the owner writes: the model in Settings and every account's, each
/// once. A model on this computer is no company. For the phone, which asks its owner before it sends anything.
pub fn companies(store: &Store, cfg: &Config) -> Result<Vec<String>> {
    let mut names: Vec<String> = company(&cfg.llm.provider, &cfg.llm.base_url).into_iter().chain(list(store)?.iter().filter_map(|a| company(&a.provider, &a.base_url))).collect();
    names.sort();
    names.dedup();
    Ok(names)
}

pub(crate) fn company(provider: &str, base_url: &str) -> Option<String> {
    if let Some(spec) = spec_for(provider) {
        return Some(match spec.id {
            "claude-cli" => "Anthropic".into(),
            "codex-cli" => "OpenAI".into(),
            "gemini-cli" | "antigravity-cli" => "Google".into(),
            "grok-cli" => "xAI".into(),
            "copilot-cli" => "GitHub".into(),
            "cursor-cli" => "Cursor".into(),
            // These send it on to whatever they are set up with, which Heron can't see.
            _ => format!("the AI set up in {}", spec.display_name.split(" (").next().unwrap_or(spec.id)),
        });
    }
    let url = url::Url::parse(base_url.trim()).ok();
    if url.as_ref().is_some_and(is_loopback) {
        return None;
    }
    Some(match url.as_ref().and_then(|u| u.host_str()).unwrap_or_default() {
        "api.openai.com" => "OpenAI".into(),
        "generativelanguage.googleapis.com" => "Google".into(),
        "openrouter.ai" => "OpenRouter".into(),
        "api.groq.com" => "Groq".into(),
        "api.mistral.ai" => "Mistral".into(),
        "api.x.ai" => "xAI".into(),
        "api.deepseek.com" => "DeepSeek".into(),
        "api.anthropic.com" => "Anthropic".into(),
        "" => "an AI provider".into(),
        other => other.into(),
    })
}

pub fn list(store: &Store) -> Result<Vec<Account>> {
    match store.kv_read(KEY)? {
        None => Ok(vec![]),
        Some(raw) => serde_json::from_str(&raw).context("model accounts could not be read"),
    }
}

pub fn get(store: &Store, id: &str) -> Result<Account> {
    list(store)?.into_iter().find(|a| a.id == id).ok_or_else(|| anyhow::anyhow!("unknown_account"))
}

fn save_all(store: &Store, accounts: &[Account]) -> Result<()> {
    store.kv_set(KEY, &serde_json::to_string(accounts)?)
}

/// What the owner sets. `key`: None keeps the saved one, empty removes it.
#[derive(Debug, Clone, Default, Deserialize)]
#[serde(default)]
pub struct Draft {
    pub name: String,
    pub provider: String,
    pub model: String,
    pub base_url: String,
    pub separate_login: bool,
    pub key: Option<String>,
}

/// The host a key is tied to: scheme, name and port, so a key saved for one server is never sent to
/// another, or in the clear.
pub(crate) fn origin(base_url: &str) -> Option<String> {
    let url = url::Url::parse(base_url).ok()?;
    url.host_str()?;
    Some(url.origin().ascii_serialization())
}

pub(crate) fn is_loopback(url: &url::Url) -> bool {
    match url.host() {
        Some(url::Host::Domain(d)) => d.eq_ignore_ascii_case("localhost"),
        Some(url::Host::Ipv4(ip)) => ip.is_loopback(),
        Some(url::Host::Ipv6(ip)) => ip.is_loopback(),
        None => false,
    }
}

fn check(draft: &Draft) -> Result<Account> {
    let name = draft.name.trim();
    if name.is_empty() || name.chars().count() > 60 || name.chars().any(char::is_control) {
        bail!("Give the account a name of up to 60 characters.");
    }
    let provider = draft.provider.trim();
    let model = draft.model.trim();
    if !model.is_empty() && crate::job_opts::check_model_pin(model).is_err() {
        bail!("That is not a model name: no spaces, no leading dash, at most 80 characters.");
    }
    let mut account = Account { id: String::new(), name: name.into(), provider: provider.into(), model: model.into(), base_url: String::new(), separate_login: false, has_key: false };
    if let Some(spec) = spec_for(provider) {
        if spec.id == "custom-cli" || spec.needs_allow_agent_tools {
            bail!("{} cannot be used as an account: Heron cannot turn its own tools off.", spec.display_name);
        }
        if draft.separate_login && spec.config_dir_env.is_none() {
            bail!("{} keeps one login on this computer, so it cannot have a separate one.", spec.display_name);
        }
        if draft.key.as_deref().is_some_and(|k| !k.trim().is_empty()) {
            bail!("{} signs in with its own login. To use an API key, add the account as an API key provider.", spec.display_name);
        }
        account.separate_login = draft.separate_login;
        return Ok(account);
    }
    if provider != "http" && provider != "anthropic" {
        bail!("Pick a provider from the list.");
    }
    if model.is_empty() {
        bail!("Say which model this account uses.");
    }
    let base = draft.base_url.trim().trim_end_matches('/');
    let url = check_address(base)?;
    if !(url.scheme() == "https" || is_loopback(&url)) {
        bail!("The address must start with https://, unless the model runs on this computer.");
    }
    account.base_url = base.into();
    Ok(account)
}

fn check_address(base: &str) -> Result<url::Url> {
    let url = url::Url::parse(base).ok().filter(|u| matches!(u.scheme(), "http" | "https") && u.host_str().is_some()).ok_or_else(|| anyhow::anyhow!("The address must be a full URL, such as https://api.openai.com/v1."))?;
    if !url.username().is_empty() || url.password().is_some() || url.query().is_some() || url.fragment().is_some() {
        bail!("Leave keys and options out of the address.");
    }
    Ok(url)
}

fn check_key(key: &str) -> Result<()> {
    if key.is_empty() || key.len() > 4096 || key.chars().any(|c| c.is_control() || c.is_whitespace()) {
        bail!("That does not look like an API key.");
    }
    Ok(())
}

fn secret_name(id: &str) -> String {
    format!("model_account_key:{id}")
}

#[derive(Serialize, Deserialize)]
struct SavedKey {
    origin: String,
    key: String,
}

fn store_key(cfg: &Config, account: &Account, key: &str) -> Result<()> {
    let key = key.trim();
    if key.len() > 4096 || key.chars().any(|c| c.is_control() || c.is_whitespace()) {
        bail!("That does not look like an API key.");
    }
    let origin = origin(&account.base_url).context("the account has no address")?;
    let value = serde_json::to_string(&SavedKey { origin, key: key.into() })?;
    put_secret(cfg, &account.id, &value)
}

fn put_secret(cfg: &Config, id: &str, value: &str) -> Result<()> {
    let name = secret_name(id);
    if cfg.vault_available() {
        cfg.store_vault_only_secret(&name, value)
    } else {
        cfg.store_secret(&name, value)
    }
}

/// Delete an account's key once the list without it is saved. When that fails, the list goes back to
/// `old`, so the account is still there to try again.
fn delete_key_or(cfg: &Config, store: &Store, id: &str, old: &[Account]) -> Result<()> {
    let deleted = delete_key(cfg, id);
    if deleted.is_err() {
        save_all(store, old)?;
    }
    deleted
}

fn delete_key(cfg: &Config, id: &str) -> Result<()> {
    let name = secret_name(id);
    if cfg.vault_available() {
        cfg.delete_vault_only_secret(&name)?;
        cfg.clear_legacy_secret(&name)
    } else {
        cfg.store_secret(&name, "")
    }
}

/// The key for the account a turn runs on, only when it was saved for the server `cfg` points at.
/// `Config::api_key` calls this whenever `llm.account` is set, and looks nowhere else.
pub fn key_for(cfg: &Config) -> Option<String> {
    let saved: SavedKey = serde_json::from_str(&cfg.secret(&secret_name(&cfg.llm.account))?).ok()?;
    (Some(saved.origin) == origin(&cfg.llm.base_url) && !saved.key.is_empty()).then_some(saved.key)
}

/// The saved list `raw`, brought from another computer: an account has a key only when this computer
/// holds one for it. None when the list cannot be read.
pub(crate) fn with_keys_of_this_computer(cfg: &Config, raw: &str) -> Option<String> {
    let mut accounts: Vec<Account> = serde_json::from_str(raw).ok()?;
    for account in accounts.iter_mut().filter(|a| a.has_key) {
        account.has_key = cfg.secret(&secret_name(&account.id)).is_some();
    }
    serde_json::to_string(&accounts).ok()
}

fn name_free(accounts: &[Account], name: &str, id: &str) -> Result<()> {
    if accounts.iter().any(|a| a.id != id && a.name.eq_ignore_ascii_case(name)) {
        bail!("name_taken");
    }
    Ok(())
}

pub fn create(cfg: &Config, store: &Store, draft: &Draft) -> Result<Account> {
    let mut account = check(draft)?;
    let mut accounts = list(store)?;
    if accounts.len() >= MAX_ACCOUNTS {
        bail!("Remove an account first: {MAX_ACCOUNTS} is the most Heron keeps.");
    }
    name_free(&accounts, &account.name, "")?;
    account.id = uuid::Uuid::new_v4().simple().to_string();
    if let Some(key) = draft.key.as_deref().filter(|k| !k.trim().is_empty()) {
        store_key(cfg, &account, key)?;
        account.has_key = true;
    }
    accounts.push(account.clone());
    if let Err(e) = save_all(store, &accounts) {
        let _ = delete_key(cfg, &account.id);
        return Err(e);
    }
    Ok(account)
}

/// Change an account. Its provider stays. Moving it to another server drops the saved key unless
/// the same request gives one.
pub fn update(cfg: &Config, store: &Store, id: &str, draft: &Draft) -> Result<Account> {
    let mut accounts = list(store)?;
    let at = accounts.iter().position(|a| a.id == id).ok_or_else(|| anyhow::anyhow!("unknown_account"))?;
    let before = accounts[at].clone();
    let mut account = check(&Draft { provider: before.provider.clone(), ..draft.clone() })?;
    name_free(&accounts, &account.name, id)?;
    account.id = before.id.clone();
    let moved = origin(&before.base_url) != origin(&account.base_url);
    let key = draft.key.as_deref().map(str::trim);
    let new_key = key.filter(|k| !k.is_empty());
    let drop_key = new_key.is_none() && (key.is_some() || (moved && before.has_key));
    account.has_key = new_key.is_some() || (before.has_key && !drop_key);
    let old_list = accounts.clone();
    accounts[at] = account.clone();
    if let Some(key) = new_key {
        let old_key = cfg.secret(&secret_name(id));
        store_key(cfg, &account, key)?;
        if let Err(e) = save_all(store, &accounts) {
            // The account stays as it was, and so does the key it is used with.
            let _ = match old_key {
                Some(old) => put_secret(cfg, id, &old),
                None => delete_key(cfg, id),
            };
            return Err(e);
        }
    } else {
        save_all(store, &accounts)?;
        if drop_key {
            delete_key_or(cfg, store, id, &old_list)?;
        }
    }
    Ok(account)
}

/// Remove an account, its key, and the separate CLI login folder Heron made for it. The login the
/// CLI keeps for the whole computer is not touched. Refused while an agent still uses it.
pub fn remove(cfg: &Config, store: &Store, id: &str) -> Result<()> {
    let mut accounts = list(store)?;
    let at = accounts.iter().position(|a| a.id == id).ok_or_else(|| anyhow::anyhow!("unknown_account"))?;
    let users: Vec<String> = crate::agents::list(store)?.into_iter().filter(|a| a.account.as_deref() == Some(id)).map(|a| a.name).collect();
    if !users.is_empty() {
        bail!("in_use: {}", users.join(", "));
    }
    let old_list = accounts.clone();
    let account = accounts.remove(at);
    save_all(store, &accounts)?;
    if account.has_key {
        delete_key_or(cfg, store, id, &old_list)?;
    }
    clear_limit(store, id)?;
    if account.separate_login {
        let dir = login_dir(cfg, &account);
        if dir.exists() {
            std::fs::remove_dir_all(&dir).with_context(|| format!("the account is gone, but its login folder could not be removed: {}", dir.display()))?;
        }
    }
    Ok(())
}

/// The separate login folder, inside Heron's home, which no tool may read.
pub fn login_dir(cfg: &Config, account: &Account) -> PathBuf {
    let home = std::path::absolute(&cfg.home).unwrap_or_else(|_| cfg.home.clone());
    home.join("accounts").join(&account.id)
}

/// Make the separate login folder, readable by the owner only.
pub fn ensure_login_dir(cfg: &Config, account: &Account) -> Result<()> {
    if !account.separate_login {
        return Ok(());
    }
    cfg.ensure_home()?;
    let dir = login_dir(cfg, account);
    std::fs::create_dir_all(&dir).with_context(|| format!("could not make {}", dir.display()))?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700))?;
    }
    Ok(())
}

/// The settings a turn on this account runs under: the owner's, with the model part replaced.
/// `model` is the agent's own model, when it names one. Permissions, sandbox and limits stay.
pub fn config_for(cfg: &Config, account: &Account, model: Option<&str>) -> Config {
    let mut out = cfg.clone();
    let llm = &mut out.llm;
    let model = model.map(str::trim).filter(|m| !m.is_empty()).unwrap_or(&account.model).to_string();
    if !llm.cli_config_dir.trim().is_empty() {
        llm.other_config_dirs.push(llm.cli_config_dir.clone());
    }
    // The owner's path to a CLI's binary holds for every account of that CLI.
    if llm.provider.trim() != account.provider {
        llm.cli_command = String::new();
        llm.cli_args = vec![];
    }
    llm.account = account.id.clone();
    llm.provider = account.provider.clone();
    llm.base_url = account.base_url.clone();
    llm.api_key_env = String::new();
    llm.cli_model = if account.is_cli() { model.clone() } else { String::new() };
    llm.model = model;
    llm.cli_config_dir = if account.separate_login { login_dir(cfg, account).to_string_lossy().into_owned() } else { String::new() };
    // These name models of the provider in Settings.
    llm.fallback_models = vec![];
    llm.fast_model = String::new();
    llm.embedding_model = String::new();
    out
}

/// The metered model client for [`config_for`]'s settings.
pub fn client(cfg: &Config, store: &Store) -> Result<Arc<dyn Llm>> {
    #[cfg(test)]
    if let Some(fake) = test_clients::get(&cfg.llm.account) {
        return Ok(fake);
    }
    let llm = crate::llm::SwappableLlm::new(crate::llm::build_with_store(cfg, Some(store))?);
    llm.meter_and_stand_by(store.clone(), cfg.clone());
    Ok(Arc::new(llm))
}

/// A client that talks only to this account. No standby switch and no provider failover, so a
/// key probe cannot be answered by another account.
pub(crate) fn probe_client(cfg: &Config, store: &Store) -> Result<Arc<dyn Llm>> {
    #[cfg(test)]
    if let Some(fake) = test_clients::get(&cfg.llm.account) {
        return Ok(fake);
    }
    crate::llm::build_with_store(cfg, Some(store))
}

/// The maker's name as the owner knows it. A server of the owner's own is not named.
pub fn maker(provider: &str, base_url: &str) -> String {
    if let Some(spec) = spec_for(provider) {
        return match spec.id {
            "claude-cli" => "Claude",
            "codex-cli" => "ChatGPT",
            "gemini-cli" => "Gemini",
            "grok-cli" => "Grok",
            _ => spec.display_name.split(" (").next().unwrap_or("Another AI"),
        }
        .into();
    }
    if let Some(preset) = PRESETS.iter().find(|p| p.base_url.trim_end_matches('/') == base_url.trim().trim_end_matches('/')) {
        let name = preset.name.split(" (").next().unwrap_or(preset.name);
        return name.strip_suffix(" models").unwrap_or(name).into();
    }
    match url::Url::parse(base_url.trim()).is_ok_and(|u| is_loopback(&u)) {
        true => "Your own model".into(),
        false => "Another AI".into(),
    }
}

/// A model's name as the phone sees it. A server at home often names a model by its file, and the folders say who owns it.
pub fn shown(model: &str) -> &str {
    let is_path = model.starts_with(['/', '~', '\\']) || model.starts_with("file:") || model.as_bytes().get(1..3).is_some_and(|b| b == b":\\" || b == b":/");
    if !is_path {
        return model;
    }
    model.rsplit(['/', '\\']).find(|part| !part.is_empty()).unwrap_or("model")
}

/// The owner's own name for an account, when it can't be a login or a key.
pub fn plain(name: &str) -> Option<&str> {
    let name = name.trim();
    let secret = name.contains(['@', '/', '\\']) || crate::util::redact_secrets(name) != name || name.split_whitespace().any(|w| w.chars().count() > 20);
    (!secret && !name.is_empty()).then_some(name)
}

/// The model in Settings: a sign-in through a program has a model of its own there.
pub(crate) fn settings_model(cfg: &Config) -> &str {
    if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) { &cfg.llm.cli_model } else { &cfg.llm.model }
}

/// Whether the account can be used now, and what to do when it cannot. No keychain read.
pub fn blocker(account: &Account) -> Option<String> {
    if account.is_cli() || account.has_key || crate::llm::endpoint_is_local(&account.base_url) {
        return None;
    }
    Some(format!("{} has no API key yet.", account.name))
}

/// Where the owner lets unattended work use a subscription login, as the Mac app words it.
pub(crate) const UNATTENDED_SWITCH: &str = "Settings › AI accounts, \"Let schedules use a subscription login\"";

/// Is this a subscription login that unattended work must not use? A CLI not marked either way
/// counts as one. Works for the model in Settings and for [`config_for`]'s settings alike.
pub fn subscription_held(cfg: &Config) -> bool {
    let provider = cfg.llm.provider.trim();
    crate::cli_llm::is_cli_provider(provider) && cfg.llm.cli_subscription.get(provider) != Some(&false) && !cfg.llm.allow_unattended_subscription
}

/// Is the account's CLI signed in? None when the CLI cannot say, or for a key account.
pub async fn probe(cfg: &Config, account: &Account) -> Option<crate::cli_llm::ProviderStatus> {
    let spec: CliSpec = spec_for(&account.provider)?;
    Some(crate::cli_llm::probe_status(&config_for(cfg, account, None), &spec).await)
}

/// The model names an API-key account offers (`GET /models`), at most 500.
pub async fn models(cfg: &Config, account: &Account) -> Result<Vec<String>> {
    if account.is_cli() {
        return Ok(vec![]);
    }
    models_at(&account.name, &account.provider, &account.base_url, config_for(cfg, account, None).api_key()).await.map(for_chat)
}

/// What a model menu asks about. No address: the model in Settings. No key: the one saved for that address.
#[derive(Default, Deserialize)]
#[serde(default)]
pub struct Menu {
    pub provider: String,
    pub base_url: String,
    pub key: String,
}

/// The models to choose from before anything is saved, newest first. A key only goes to the provider it is
/// for: a typed one is refused when it plainly belongs to another, and a saved or found one is used only at
/// the address in Settings.
pub async fn menu(cfg: &Config, ask: &Menu) -> Result<Vec<String>> {
    let base = ask.base_url.trim().trim_end_matches('/');
    if base.is_empty() {
        if spec_for(&cfg.llm.provider).is_some() {
            return Ok(suggested_models(&cfg.llm.provider).iter().map(|m| m.to_string()).collect());
        }
        if crate::llm::is_demo(cfg) {
            return Ok(vec![]);
        }
        return settings_models(cfg).await.map(for_chat);
    }
    let provider = match ask.provider.trim() {
        "anthropic" => "anthropic",
        "" | "http" => "http",
        _ => bail!("Pick a provider from the list."),
    };
    check_address(base)?;
    // As in Settings, a server on the owner's own network needs no https.
    let mut there = cfg.llm.clone();
    there.base_url = base.into();
    if !there.endpoint_takes_a_key() {
        bail!("The address must start with https://, unless the model runs on your own network.");
    }
    let here = origin(base);
    let at = |p: &&Preset| origin(p.base_url) == here;
    let typed = ask.key.trim();
    let key = if typed.is_empty() {
        let saved = if origin(cfg.llm.base_url.trim()) == here { cfg.api_key() } else { None };
        if saved.is_none() && PRESETS.iter().find(at).is_some_and(|p| !p.key_page.is_empty()) {
            bail!("Enter an API key to see its models.");
        }
        saved
    } else {
        check_key(typed)?;
        if typed.starts_with("sk-ant-oat") {
            bail!("That is a sign-in token from a Claude subscription, not an API key. Make an API key on Anthropic's page.");
        }
        if let Some(owner) = PRESETS.iter().find(|p| p.key_starts.iter().any(|start| typed.starts_with(start))).filter(|p| !at(p)) {
            bail!("That looks like a key for {}. It was not sent anywhere.", owner.short);
        }
        Some(typed.to_string())
    };
    let name = company(provider, base).unwrap_or_else(|| "The model server on this computer".into());
    models_at(&name, provider, base, key).await.map(for_chat)
}

/// Without the models that make pictures, sound or numbers and can't answer in a chat. A provider's list has
/// only names to go by, so when nothing would be left, all of it stays.
pub(crate) fn for_chat(models: Vec<String>) -> Vec<String> {
    const OTHER: &[&str] = &["embed", "embedding", "embeddings", "whisper", "tts", "dall", "moderation", "transcribe", "realtime", "sora", "image", "imagen", "veo", "audio", "rerank", "babbage", "davinci"];
    let chat: Vec<String> = models.iter().filter(|m| !m.to_lowercase().split(|c: char| !c.is_ascii_alphanumeric()).any(|part| OTHER.contains(&part))).cloned().collect();
    if chat.is_empty() { models } else { chat }
}

/// The model names the provider in Settings offers. Empty for a CLI, which cannot list its own.
pub(crate) async fn settings_models(cfg: &Config) -> Result<Vec<String>> {
    if spec_for(&cfg.llm.provider).is_some() {
        return Ok(vec![]);
    }
    let name = company(&cfg.llm.provider, &cfg.llm.base_url).unwrap_or_else(|| "The model server on this computer".into());
    models_at(&name, &cfg.llm.provider, &cfg.llm.base_url, cfg.api_key()).await
}

async fn models_at(name: &str, provider: &str, base: &str, key: Option<String>) -> Result<Vec<String>> {
    let base = base.trim_end_matches('/');
    // Settings reaches Anthropic at its OpenAI-compatible address, but the list there is Anthropic's own.
    let anthropic = provider == "anthropic" || url::Url::parse(base).is_ok_and(|u| u.host_str() == Some("api.anthropic.com"));
    let url = match anthropic {
        true => format!("{}/v1/models?limit=500", base.strip_suffix("/v1").unwrap_or(base)),
        false => format!("{base}/models"),
    };
    // A redirect could carry the key to another server.
    let client = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).timeout(std::time::Duration::from_secs(20)).build()?;
    let mut req = client.get(url);
    if let Some(key) = key {
        req = if anthropic { req.header("x-api-key", key).header("anthropic-version", "2023-06-01") } else { req.bearer_auth(key) };
    }
    let resp = req.send().await.map_err(|e| anyhow::anyhow!("{} could not be reached: {}", name, e.without_url()))?;
    match resp.status().as_u16() {
        200 => {}
        401 | 403 => bail!("{} refused the API key.", name),
        code => bail!("{} answered {code} when asked for its models.", name),
    }
    let body: serde_json::Value = resp.json().await.map_err(|_| anyhow::anyhow!("{} did not send a list of models.", name))?;
    // Newest first where the provider says when a model came out: seconds, or a date at Anthropic.
    let made = |m: &serde_json::Value| m["created"].as_i64().or_else(|| Some(chrono::DateTime::parse_from_rfc3339(m["created_at"].as_str()?).ok()?.timestamp())).unwrap_or(0);
    let mut found: Vec<(i64, String)> = body["data"].as_array().into_iter().flatten().filter_map(|m| Some((made(m), m["id"].as_str()?))).map(|(at, id)| (at, id.strip_prefix("models/").unwrap_or(id).to_string())).filter(|(_, id)| crate::job_opts::check_model_pin(id).is_ok()).collect();
    found.sort_by(|a, b| b.0.cmp(&a.0).then_with(|| a.1.cmp(&b.1)));
    let mut seen = std::collections::HashSet::new();
    Ok(found.into_iter().map(|(_, id)| id).filter(|id| seen.insert(id.clone())).take(500).collect())
}

/// What came of a key: an account that answered, or the models to choose from when none is a clear first choice.
pub struct Connected {
    pub account: Option<Account>,
    pub models: Vec<String>,
}

/// The provider a key belongs to. A key is only ever sent to the provider it is for, so one that
/// plainly belongs to another than the owner chose is refused here.
pub fn preset_for(key: &str, chosen: &str) -> Result<&'static Preset> {
    let key = key.trim();
    if key.starts_with("sk-ant-oat") {
        bail!("That is a sign-in token from a Claude subscription, not an API key. Make an API key on Anthropic's page.");
    }
    let named = PRESETS.iter().find(|p| p.key_starts.iter().any(|start| key.starts_with(start)));
    if chosen.is_empty() {
        return named.context("Choose which provider this key is from.");
    }
    let preset = PRESETS.iter().find(|p| p.id == chosen && !p.key_page.is_empty()).context("Pick a provider from the list.")?;
    match named {
        Some(other) if other.id != preset.id => bail!("That looks like a key for {}, not {}. It was not sent anywhere.", other.short, preset.short),
        _ => Ok(preset),
    }
}

/// Make an account from a key alone: ask the provider for its models, pick one, and have it answer
/// once. A key that does not work leaves nothing behind.
pub async fn connect(cfg: &Config, store: &Store, preset: &Preset, key: &str, model: &str) -> Result<Connected> {
    let key = key.trim();
    check_key(key)?;
    let models = models_at(preset.short, preset.provider, preset.base_url, Some(key.into())).await?;
    let model = match model.trim() {
        "" => preset.first_choice.iter().find(|m| models.iter().any(|have| have == *m)).map(|m| m.to_string()),
        typed => Some(typed.to_string()),
    };
    let models = for_chat(models);
    let Some(model) = model else { return Ok(Connected { account: None, models }) };
    let taken = list(store)?;
    let name = (1..).map(|n| if n == 1 { preset.short.to_string() } else { format!("{} {n}", preset.short) }).find(|n| name_free(&taken, n, "").is_ok()).unwrap_or_default();
    let draft = Draft { name, provider: preset.provider.into(), model, base_url: preset.base_url.into(), key: Some(key.into()), ..Default::default() };
    let account = create(cfg, store, &draft)?;
    // Some providers list their models for anyone, and a key without credit still lists them.
    if let Err(e) = answers(cfg, store, &account).await {
        remove(cfg, store, &account.id)?;
        bail!("{} did not answer with this key, so it was not saved. {e:#}", preset.short);
    }
    Ok(Connected { account: Some(account), models })
}

pub(crate) async fn answers(cfg: &Config, store: &Store, account: &Account) -> Result<()> {
    let mut cfg = config_for(cfg, account, None);
    cfg.llm.max_retries = 0;
    let request = crate::llm::ChatRequest { messages: vec![crate::llm::Message::user("Reply with the word ready.")], ..Default::default() };
    match crate::spending::as_bot(format!("account:{}", account.id), probe_client(&cfg, store)?.chat(request, &|_| {})).await {
        Ok(_) => Ok(()),
        // The owner's own spending limit says nothing about the key.
        Err(e) if crate::spending::is_stop(&e) => Ok(()),
        Err(e) => Err(e),
    }
}

/// The model in Settings, where a limit is recorded for it too.
pub const SETTINGS: &str = "settings";

fn session_key(session_id: &str) -> String {
    format!("session_account:{session_id}")
}

/// Run one conversation on an account, whichever agent it belongs to. Empty clears it, and the
/// agent's own account (or the model in Settings) answers again. [`SETTINGS`] runs it on the model in
/// Settings even when its agent has an account of its own.
pub fn bind_session(store: &Store, session_id: &str, account: &str) -> Result<()> {
    if account.is_empty() {
        return store.kv_delete(&session_key(session_id));
    }
    if account != SETTINGS {
        get(store, account)?;
    }
    store.kv_set(&session_key(session_id), account)
}

/// The account bound to the conversation itself, if any.
pub fn session_account(store: &Store, session_id: &str) -> Result<Option<String>> {
    Ok(store.kv_read(&session_key(session_id))?.filter(|s| !s.is_empty()))
}

/// Record that an account's provider refuses more work until `until` (unix seconds). [`SETTINGS`]
/// names the model in Settings. A later time already recorded stays.
pub fn note_limited(store: &Store, account: &str, until: i64) -> Result<()> {
    if limited_until(store, account).is_some_and(|t| t >= until) {
        return Ok(());
    }
    store.kv_set(&format!("account_limit:{account}"), &until.to_string())
}

/// Forget what kept an account from answering: its limit is over, or its key, sign-in or model was changed.
pub fn clear_limit(store: &Store, account: &str) -> Result<()> {
    store.kv_delete(&crate::llm::standby::key(account))?;
    store.kv_delete(&format!("account_limit:{account}"))
}

/// When the account's limit ends, while it is still in force.
pub fn limited_until(store: &Store, account: &str) -> Option<i64> {
    store.kv_get(&format!("account_limit:{account}")).and_then(|t| t.parse::<i64>().ok()).filter(|t| *t > crate::util::now_ts())
}

/// The accounts that can take work now: set up, and not limited. In the owner's order.
pub fn available(store: &Store) -> Result<Vec<Account>> {
    Ok(list(store)?.into_iter().filter(|a| blocker(a).is_none() && limited_until(store, &a.id).is_none()).collect())
}

/// When a provider's refusal means "you have used up your allowance", the time it ends. None for any
/// other error. The providers word it differently, so an unreadable time counts as an hour, and a
/// plain "too many requests" as ten minutes.
pub fn limit_from_error(text: &str, now: chrono::DateTime<chrono::Local>) -> Option<i64> {
    static RE: std::sync::OnceLock<[regex::Regex; 3]> = std::sync::OnceLock::new();
    let [epoch, wait, clock] = RE.get_or_init(|| {
        [
            r"limit reached\|(\d{10})\b",
            r"(?:try again|resets?|available again|retry) (?:again )?in (?:about )?((?:\d+ ?(?:days?|d|hours?|hrs?|h|minutes?|mins?|m|seconds?|secs?|s)\b[ ,]*(?:and )?)+)",
            r"(?:resets?|try again)(?: at)? (\d{1,2})(?::(\d{2}))? ?(am|pm)\b(?: \(([a-z0-9_+/-]+)\))?",
        ]
        .map(|p| regex::Regex::new(p).expect("a fixed pattern"))
    });
    let lower = text.to_lowercase();
    let used_up = ["usage limit", "hit your limit", "limit reached", "quota exceeded", "exceeded your current quota", "insufficient_quota", "resource_exhausted", "out of credits", "weekly limit"].iter().any(|p| lower.contains(p));
    let busy = crate::provider_failover::status_in(text) == Some(429) || ["rate limit", "rate_limit", "too many requests"].iter().any(|p| lower.contains(p));
    if !used_up && !busy {
        return None;
    }
    let ts = now.timestamp();
    let most = ts + 8 * 24 * 3600;
    if let Some(t) = epoch.captures(&lower).and_then(|c| c[1].parse::<i64>().ok()) {
        return Some(t.clamp(ts + 60, most));
    }
    if let Some(c) = wait.captures(&lower) {
        static PART: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
        let part = PART.get_or_init(|| regex::Regex::new(r"(\d+) ?([dhms])").expect("a fixed pattern"));
        let secs = part.captures_iter(&c[1]).fold(0i64, |sum, p| {
            let unit = match &p[2] { "d" => 86_400, "h" => 3_600, "m" => 60, _ => 1 };
            sum.saturating_add(p[1].parse::<i64>().unwrap_or(0).saturating_mul(unit))
        });
        return Some(ts.saturating_add(secs).clamp(ts + 60, most));
    }
    if let Some(c) = clock.captures(&lower) {
        let hour = c[1].parse::<u32>().ok().filter(|h| (1..=12).contains(h))? % 12 + if &c[3] == "pm" { 12 } else { 0 };
        let minute = c.get(2).and_then(|m| m.as_str().parse().ok()).unwrap_or(0);
        // The next time a clock there shows it. A name that is not known counts as the time here.
        let zone = c.get(4).and_then(|z| chrono_tz::TZ_VARIANTS.iter().find(|t| t.name().eq_ignore_ascii_case(z.as_str())));
        return match zone {
            Some(zone) => next_at(*zone, ts, hour, minute),
            None => next_at(chrono::Local, ts, hour, minute),
        };
    }
    Some(ts + if used_up { 3_600 } else { 600 })
}

/// The first moment after `ts` at which a clock in `zone` shows this time.
fn next_at<Z: chrono::TimeZone>(zone: Z, ts: i64, hour: u32, minute: u32) -> Option<i64> {
    let today = zone.timestamp_opt(ts, 0).single()?.date_naive();
    (0..3).filter_map(|day| {
        let at = (today + chrono::Days::new(day)).and_hms_opt(hour, minute, 0)?;
        // An hour that the clock skips has no moment of its own.
        let at = zone.from_local_datetime(&at).earliest().or_else(|| zone.from_local_datetime(&(at + chrono::Duration::hours(1))).earliest())?;
        Some(at.timestamp())
    }).find(|at| *at > ts)
}

/// Tests put a scripted model behind an account id. Ids are random, so tests cannot collide.
#[cfg(test)]
pub(crate) mod test_clients {
    use super::*;
    use std::collections::HashMap;
    use std::sync::{Mutex, OnceLock};

    fn map() -> &'static Mutex<HashMap<String, Arc<dyn Llm>>> {
        static MAP: OnceLock<Mutex<HashMap<String, Arc<dyn Llm>>>> = OnceLock::new();
        MAP.get_or_init(Default::default)
    }
    pub fn set(id: &str, llm: Arc<dyn Llm>) {
        map().lock().unwrap().insert(id.into(), llm);
    }
    pub fn get(id: &str) -> Option<Arc<dyn Llm>> {
        map().lock().unwrap().get(id).cloned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn home() -> (tempfile::TempDir, Config, Store) {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        cfg.enroll_test_vault();
        (dir, cfg, Store::in_memory().unwrap())
    }

    fn openai(key: &str) -> Draft {
        Draft { name: "ChatGPT".into(), provider: "http".into(), model: "gpt-6.3-astra".into(), base_url: "https://api.openai.com/v1/".into(), key: Some(key.into()), ..Default::default() }
    }

    #[test]
    fn the_phone_hears_which_companies_read_along() {
        let (_d, mut cfg, store) = home();
        (cfg.llm.provider, cfg.llm.base_url) = ("http".into(), "http://localhost:11434/v1".into());
        assert!(companies(&store, &cfg).unwrap().is_empty(), "a model on this computer is no company");
        create(&cfg, &store, &openai("sk-one")).unwrap();
        create(&cfg, &store, &Draft { name: "Second".into(), ..openai("sk-two") }).unwrap();
        assert_eq!(companies(&store, &cfg).unwrap(), ["OpenAI"], "each company once");
        cfg.llm.provider = "claude-cli".into();
        assert_eq!(companies(&store, &cfg).unwrap(), ["Anthropic", "OpenAI"]);
        assert_eq!(company("http", "https://ai.example.com/v1").as_deref(), Some("ai.example.com"));
        assert!(company("http", "").is_some(), "an address nobody can read is still named as someone else's");
    }

    #[test]
    fn a_key_is_used_only_by_its_account_and_only_at_its_server() {
        let (_d, cfg, store) = home();
        cfg.store_api_key("main-key").unwrap();
        let a = create(&cfg, &store, &openai("sk-one")).unwrap();
        let b = create(&cfg, &store, &Draft { name: "Second".into(), key: None, ..openai("") }).unwrap();
        assert!(!store.kv_get(KEY).unwrap().contains("sk-one"), "the list never holds a key");
        assert_eq!(config_for(&cfg, &a, None).api_key().as_deref(), Some("sk-one"));
        assert_eq!(config_for(&cfg, &b, None).api_key(), None, "no fallback to the key in Settings");
        let mut elsewhere = config_for(&cfg, &a, None);
        for url in ["https://evil.example/v1", "http://api.openai.com/v1", "https://api.openai.com:8443/v1"] {
            elsewhere.llm.base_url = url.into();
            assert_eq!(elsewhere.api_key(), None, "{url}");
        }
        assert_eq!(cfg.api_key().as_deref(), Some("main-key"));
    }

    #[test]
    fn moving_an_account_to_another_server_drops_its_key() {
        let (_d, cfg, store) = home();
        let a = create(&cfg, &store, &openai("sk-one")).unwrap();
        let same = update(&cfg, &store, &a.id, &Draft { model: "gpt-6-luna".into(), key: None, ..openai("") }).unwrap();
        assert!(same.has_key && same.model == "gpt-6-luna");
        let moved = update(&cfg, &store, &a.id, &Draft { base_url: "https://openrouter.ai/api/v1".into(), key: None, ..openai("") }).unwrap();
        assert!(!moved.has_key && blocker(&moved).is_some());
        assert_eq!(cfg.secret(&secret_name(&a.id)), None);
    }

    #[test]
    fn a_change_that_cannot_be_saved_leaves_the_account_and_its_key() {
        let (_d, cfg, store) = home();
        let a = create(&cfg, &store, &openai("sk-one")).unwrap();
        store.execute_batch_for_test("CREATE TEMP TRIGGER stuck BEFORE UPDATE ON kv WHEN new.k='model_accounts' BEGIN SELECT RAISE(ABORT, 'disk busy'); END;");
        let elsewhere = Draft { base_url: "https://openrouter.ai/api/v1".into(), ..openai("sk-two") };
        for (what, draft) in [("cleared", openai("")), ("moved", Draft { key: None, ..elsewhere.clone() }), ("moved with a key", elsewhere), ("another key", openai("sk-two"))] {
            assert!(update(&cfg, &store, &a.id, &draft).is_err(), "{what}");
            assert_eq!(list(&store).unwrap(), std::slice::from_ref(&a), "{what}");
            assert_eq!(config_for(&cfg, &a, None).api_key().as_deref(), Some("sk-one"), "{what}");
        }
        assert!(remove(&cfg, &store, &a.id).is_err());
        assert_eq!(config_for(&cfg, &a, None).api_key().as_deref(), Some("sk-one"));
        store.execute_batch_for_test("DROP TRIGGER stuck;");
        remove(&cfg, &store, &a.id).unwrap();
        assert_eq!((list(&store).unwrap().len(), cfg.secret(&secret_name(&a.id))), (0, None));
    }

    #[test]
    fn a_key_is_only_sent_to_the_provider_it_is_for() {
        let id = |key: &str, chosen: &str| preset_for(key, chosen).map(|p| p.id).map_err(|e| e.to_string());
        assert_eq!(id("sk-ant-api03-x", ""), Ok("anthropic"));
        assert_eq!(id(" sk-proj-x", ""), Ok("openai"));
        assert_eq!(id("sk-x", "deepseek"), Ok("deepseek"), "an unmarked key goes where the owner says");
        assert!(id("sk-x", "").unwrap_err().contains("Choose"));
        assert!(id("sk-ant-api03-x", "openai").unwrap_err().contains("Claude, not ChatGPT"));
        assert!(id("sk-ant-oat01-x", "anthropic").unwrap_err().contains("subscription"));
        assert!(id("x", "ollama").is_err());
    }

    /// A provider that lists its models for anyone, and answers only the key `good`.
    async fn provider(models: &'static [&'static str]) -> Preset {
        use axum::{http::StatusCode, routing::{get, post}, Json, Router};
        let list = serde_json::json!({"data": models.iter().map(|m| serde_json::json!({"id": m})).collect::<Vec<_>>()});
        let answer = |headers: axum::http::HeaderMap| async move {
            match headers.get("authorization").and_then(|v| v.to_str().ok()) {
                Some("Bearer good") => Ok(Json(serde_json::json!({"model": "m", "choices": [{"index": 0, "message": {"role": "assistant", "content": "ready"}, "finish_reason": "stop"}]}))),
                _ => Err((StatusCode::PAYMENT_REQUIRED, "no credit left")),
            }
        };
        let app = Router::new().route("/v1/models", get(move || async move { Json(list) })).route("/v1/chat/completions", post(answer));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base_url = Box::leak(format!("http://{}/v1", listener.local_addr().unwrap()).into_boxed_str());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        Preset { id: "p", name: "P (key)", provider: "http", base_url, key_page: "https://p.example", short: "P", key_starts: &[], first_choice: &["best", "second"] }
    }

    #[tokio::test]
    async fn a_key_alone_makes_an_account_that_has_answered() {
        let (_d, cfg, store) = home();
        crate::risk_notice::accept_current(&store).unwrap();
        let p = provider(&["other", "second"]).await;
        let e = connect(&cfg, &store, &p, "bad", "").await.err().unwrap().to_string();
        assert!(e.contains("not saved") && e.contains("no credit left"), "{e}");
        assert!(list(&store).unwrap().is_empty(), "nothing is left behind");
        let first = connect(&cfg, &store, &p, " good ", "").await.unwrap().account.unwrap();
        assert_eq!((first.name.as_str(), first.model.as_str(), first.has_key), ("P", "second", true));
        let again = connect(&cfg, &store, &p, "good", "other").await.unwrap().account.unwrap();
        assert_eq!((again.name.as_str(), again.model.as_str()), ("P 2", "other"));
        let unknown = connect(&cfg, &store, &provider(&["other"]).await, "good", "").await.unwrap();
        assert!(unknown.account.is_none() && unknown.models == ["other"], "the owner chooses");
        assert_eq!(list(&store).unwrap().len(), 2);
    }

    #[tokio::test]
    async fn a_menu_lists_the_newest_models_first_and_only_shows_a_key_to_its_own_provider() {
        use axum::{routing::get, Json, Router};
        let (_d, mut cfg, _store) = home();
        let asked = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
        let log = asked.clone();
        let list = move |headers: axum::http::HeaderMap| async move {
            log.lock().unwrap().push(headers.get("authorization").and_then(|v| v.to_str().ok()).unwrap_or("none").into());
            Json(serde_json::json!({"data": [{"id": "old", "created": 1}, {"id": "text-embedding-3", "created": 9}, {"id": "new", "created": 5}, {"id": "dated", "created_at": "1970-01-01T00:00:03Z"}, {"id": "new", "created": 2}]}))
        };
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let base_url = format!("http://{}/v1", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, Router::new().route("/v1/models", get(list))).await.unwrap() });
        let ask = |base_url: &str, key: &str| Menu { base_url: base_url.into(), key: key.into(), ..Default::default() };

        assert_eq!(menu(&cfg, &ask(&base_url, " typed ")).await.unwrap(), ["new", "dated", "old"]);
        // A key saved for another server stays here, also one saved before Heron kept what it was for.
        cfg.store_api_key("sk-saved").unwrap();
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = "https://api.openai.com/v1".into();
        menu(&cfg, &ask(&base_url, "")).await.unwrap();
        cfg.llm.base_url = base_url.clone();
        cfg.llm.key_saved_for = origin(&base_url).unwrap();
        menu(&cfg, &ask(&base_url, "")).await.unwrap();
        menu(&cfg, &Menu::default()).await.unwrap();
        assert_eq!(*asked.lock().unwrap(), ["Bearer typed", "none", "Bearer sk-saved", "Bearer sk-saved"]);

        let no = |e: Result<Vec<String>>| e.unwrap_err().to_string();
        let other = no(menu(&cfg, &ask("https://api.openai.com/v1", "sk-ant-api03-secret")).await);
        assert!(other.contains("Claude") && !other.contains("secret"), "{other}");
        assert!(no(menu(&cfg, &ask(&base_url, "sk-proj-secret")).await).contains("not sent"));
        assert!(no(menu(&cfg, &ask("https://api.openai.com/v1", "")).await).contains("Enter an API key"));
        assert!(no(menu(&cfg, &ask("http://example.com/v1", "k")).await).contains("https"));
        assert_eq!(asked.lock().unwrap().len(), 4, "a refused question is never sent");

        cfg.llm.provider = "claude-cli".into();
        assert_eq!(menu(&cfg, &Menu::default()).await.unwrap(), suggested_models("claude-cli"));
        assert_eq!(for_chat(vec!["whisper-1".into()]), ["whisper-1"]);
    }

    #[test]
    fn accounts_are_checked_before_they_are_saved() {
        let (_d, cfg, store) = home();
        let bad = |d: Draft| create(&cfg, &store, &d).unwrap_err().to_string();
        assert!(bad(Draft { base_url: "http://api.openai.com/v1".into(), ..openai("k") }).contains("https"));
        assert!(bad(Draft { base_url: "https://user:pw@api.openai.com/v1".into(), ..openai("k") }).contains("Leave keys"));
        assert!(bad(Draft { model: "--yolo".into(), ..openai("k") }).contains("model name"));
        assert!(bad(Draft { provider: "nope".into(), ..openai("k") }).contains("provider"));
        assert!(bad(Draft { provider: "goose-cli".into(), key: None, ..openai("") }).contains("own tools"));
        assert!(bad(Draft { provider: "antigravity-cli".into(), separate_login: true, key: None, ..openai("") }).contains("one login"));
        assert!(bad(Draft { provider: "claude-cli".into(), ..openai("sk") }).contains("own login"));
        assert!(list(&store).unwrap().is_empty());
        create(&cfg, &store, &Draft { base_url: "http://localhost:11434/v1".into(), key: None, ..openai("") }).unwrap();
        assert_eq!(bad(Draft { name: "chatgpt".into(), ..openai("k") }), "name_taken");
    }

    #[test]
    fn a_separate_login_has_its_own_refused_folder_and_goes_with_the_account() {
        let (dir, mut cfg, store) = home();
        let main_login = dir.path().join("main-login");
        std::fs::create_dir_all(&main_login).unwrap();
        cfg.llm.provider = "claude-cli".into();
        cfg.llm.cli_config_dir = main_login.to_string_lossy().into();
        let a = create(&cfg, &store, &Draft { name: "Second Claude".into(), provider: "claude-cli".into(), separate_login: true, ..Default::default() }).unwrap();
        ensure_login_dir(&cfg, &a).unwrap();
        let on = config_for(&cfg, &a, Some("claude-opus-5-6"));
        assert_eq!(on.llm.cli_model, "claude-opus-5-6");
        let own = login_dir(&cfg, &a);
        assert_eq!(on.llm.cli_config_dir, own.to_string_lossy());
        let roots = crate::permissions::ReadRoots::of(&on);
        for path in [own.as_path(), main_login.as_path()] {
            assert!(roots.refused_paths().iter().any(|r| path.starts_with(r)), "{} stays refused", path.display());
        }
        remove(&cfg, &store, &a.id).unwrap();
        assert!(!own.exists());
    }

    #[test]
    fn a_used_up_allowance_is_told_from_other_errors_and_timed() {
        use chrono::TimeZone;
        let now = chrono::Local.with_ymd_and_hms(2026, 12, 22, 14, 0, 0).unwrap();
        let ts = now.timestamp();
        let after = |text: &str| limit_from_error(text, now).map(|t| t - ts);
        assert_eq!(limit_from_error(&format!("Claude AI usage limit reached|{}", ts + 5000), now), Some(ts + 5000));
        assert_eq!(after("You've hit your limit \u{b7} resets 3:30pm"), Some(5400));
        assert_eq!(after("You've hit your limit \u{b7} resets 1pm"), Some(23 * 3600), "already past today");
        assert_eq!(after("You've hit your usage limit. Try again in 3 hours 12 minutes."), Some(3 * 3600 + 720));
        assert_eq!(after("usage limit; try again in 2 days 1 hour"), Some(49 * 3600));
        assert_eq!(after("You exceeded your current quota, please check your plan"), Some(3600));
        assert_eq!(after("429 Too Many Requests from https://api.openai.com/v1"), Some(600));
        for other in ["401 Unauthorized", "400 Bad Request: 14290 tokens in request 429", "invalid id a1429f", "network error", "the model's reply was cut off before it finished"] {
            assert_eq!(after(other), None, "{other}");
        }
    }

    #[test]
    fn a_reset_named_in_another_time_zone_is_that_instant() {
        use chrono::TimeZone;
        let at = |s: &str| chrono::DateTime::parse_from_rfc3339(s).unwrap();
        for (now, said, reset) in [
            ("2026-12-22T06:00:00Z", "resets 3:30pm (Asia/Manila)", "2026-12-22T07:30:00Z"),
            ("2026-12-22T09:00:00Z", "resets 3:30pm (Asia/Manila)", "2026-12-23T07:30:00Z"),
            ("2026-12-22T23:00:00Z", "resets 8am (Asia/Manila)", "2026-12-23T00:00:00Z"),
            // The clock goes back that night: the next 1pm is 25 hours later.
            ("2026-10-31T17:30:00Z", "resets 1pm (America/New_York)", "2026-11-01T18:00:00Z"),
        ] {
            let now = chrono::Local.timestamp_opt(at(now).timestamp(), 0).unwrap();
            assert_eq!(limit_from_error(&format!("You've hit your limit \u{b7} {said}"), now), Some(at(reset).timestamp()), "{said} at {now}");
        }
    }

    #[test]
    fn a_limited_account_is_not_available_until_its_time() {
        let (_d, cfg, store) = home();
        let a = create(&cfg, &store, &openai("k")).unwrap();
        let b = create(&cfg, &store, &Draft { name: "Second".into(), ..openai("k2") }).unwrap();
        create(&cfg, &store, &Draft { name: "No key".into(), key: None, ..openai("") }).unwrap();
        let ids = || available(&store).unwrap().into_iter().map(|a| a.id).collect::<Vec<_>>();
        assert_eq!(ids(), [a.id.clone(), b.id.clone()]);
        let now = crate::util::now_ts();
        note_limited(&store, &a.id, now + 500).unwrap();
        note_limited(&store, &a.id, now + 100).unwrap();
        assert_eq!(limited_until(&store, &a.id), Some(now + 500), "an earlier time does not shorten it");
        assert_eq!(ids(), std::slice::from_ref(&b.id));
        store.kv_set(&format!("account_limit:{}", a.id), &(now - 1).to_string()).unwrap();
        assert_eq!(ids().len(), 2);
    }

    #[test]
    fn an_account_in_use_is_not_removed() {
        let (_d, cfg, store) = home();
        let a = create(&cfg, &store, &openai("sk-one")).unwrap();
        let ada = crate::agents::create(&store, "Ada", "", "ask", vec![]).unwrap();
        crate::agents::set_account(&store, &ada.id, &a.id).unwrap();
        assert_eq!(remove(&cfg, &store, &a.id).unwrap_err().to_string(), "in_use: Ada");
        crate::agents::set_account(&store, &ada.id, "").unwrap();
        remove(&cfg, &store, &a.id).unwrap();
        assert_eq!(cfg.secret(&secret_name(&a.id)), None);
    }

    async fn keyed_server(accept_key: Option<&'static str>, reply: &'static str, refuse: axum::http::StatusCode) -> String {
        use axum::{routing::post, Json, Router};
        let answer = move |headers: axum::http::HeaderMap| async move {
            let ok = match accept_key {
                None => true,
                Some(want) => headers.get("authorization").and_then(|v| v.to_str().ok()) == Some(&format!("Bearer {want}")),
            };
            if ok {
                Ok(Json(serde_json::json!({"model": "m", "choices": [{"index": 0, "message": {"role": "assistant", "content": reply}, "finish_reason": "stop"}]})))
            } else {
                Err((refuse, "busy or bad key"))
            }
        };
        let app = Router::new().route("/v1/chat/completions", post(answer));
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/v1", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        url
    }

    #[tokio::test]
    async fn a_key_probe_does_not_fail_over_to_another_account() {
        let (_d, mut cfg, store) = home();
        crate::risk_notice::accept_current(&store).unwrap();
        let candidate = keyed_server(Some("good"), "ready", axum::http::StatusCode::TOO_MANY_REQUESTS).await;
        let other = keyed_server(None, "from standby", axum::http::StatusCode::UNAUTHORIZED).await;
        crate::provider_failover::save_config(
            &store,
            crate::provider_failover::FailoverConfig {
                enabled: true,
                chain: vec![crate::provider_failover::FallbackTarget { provider: "http".into(), model: "m".into(), base_url: other }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = candidate;
        cfg.llm.model = "m".into();
        cfg.llm.max_retries = 0;
        cfg.store_api_key("wrong").unwrap();
        let request = crate::llm::ChatRequest { messages: vec![crate::llm::Message::user("Reply with the word ready.")], ..Default::default() };
        let err = probe_client(&cfg, &store).unwrap().chat(request.clone(), &|_| {}).await.unwrap_err();
        assert!(err.to_string().contains("429"), "{err}");
        assert!(!err.to_string().contains("from standby"), "{err}");
        let live = client(&cfg, &store).unwrap().chat(request, &|_| {}).await.unwrap();
        assert_eq!(live.message.text(), "from standby");
        cfg.store_api_key("good").unwrap();
        let ok = probe_client(&cfg, &store).unwrap().chat(crate::llm::ChatRequest { messages: vec![crate::llm::Message::user("hi")], ..Default::default() }, &|_| {}).await.unwrap();
        assert_eq!(ok.message.text(), "ready");
    }
}

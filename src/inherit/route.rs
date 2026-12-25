//! Which model account takes over when another is at its usage limit.

use crate::accounts::{self, SETTINGS};
use crate::config::Config;
use crate::store::Store;
use anyhow::Result;

/// The login that ran out. Every account that shares it is out too.
#[derive(Debug, Clone, PartialEq)]
pub struct Out {
    login: String,
    vendor: String,
}

/// The account that goes on with the work.
#[derive(Debug, Clone, PartialEq)]
pub struct Next {
    pub id: String,
    pub name: String,
}

/// One sign-in: a CLI's login folder, or one account's own key.
fn login(cfg: &Config) -> String {
    let provider = cfg.llm.provider.trim();
    if crate::cli_llm::is_cli_provider(provider) {
        format!("{provider} {}", cfg.llm.cli_config_dir.trim())
    } else {
        format!("{} {}", cfg.llm.account, cfg.llm.base_url)
    }
}

/// Whose models an account reaches: a CLI and an API key of one company are the same.
fn vendor(cfg: &Config) -> String {
    let host = url::Url::parse(&cfg.llm.base_url).ok().and_then(|u| u.host_str().map(str::to_string)).unwrap_or_default();
    match (cfg.llm.provider.trim(), host.as_str()) {
        ("claude-cli" | "anthropic", _) => "anthropic".into(),
        ("codex-cli", _) | ("http", "api.openai.com") => "openai".into(),
        ("antigravity-cli", _) | ("http", "generativelanguage.googleapis.com") => "google".into(),
        ("http", host) => host.into(),
        (cli, _) => cli.into(),
    }
}

/// The settings a turn on `id` runs under.
fn config(cfg: &Config, store: &Store, id: &str) -> Result<Config> {
    Ok(if id == SETTINGS { cfg.clone() } else { accounts::config_for(cfg, &accounts::get(store, id)?, None) })
}

/// The account a conversation runs on now.
pub fn current(store: &Store, session: &str) -> Result<String> {
    if let Some(id) = accounts::session_account(store, session)? {
        return Ok(id);
    }
    Ok(crate::agents::bound_agent(store, session)?.and_then(|a| a.account).unwrap_or_else(|| SETTINGS.into()))
}

pub fn name(store: &Store, id: &str) -> String {
    crate::team::account_name(store, id)
}

impl Out {
    /// One of Heron's own accounts.
    pub fn account(cfg: &Config, store: &Store, id: &str) -> Result<Out> {
        let cfg = config(cfg, store, id)?;
        Ok(Out { login: login(&cfg), vendor: vendor(&cfg) })
    }

    /// The login another tool on this computer uses, by the matching CLI provider's id.
    pub fn tool(provider: &str) -> Out {
        let mut cfg = Config::default();
        cfg.llm.provider = provider.into();
        cfg.llm.cli_config_dir = String::new();
        Out { login: login(&cfg), vendor: vendor(&cfg) }
    }
}

/// The account that takes over from `out`: another company's first, then the model in Settings, then
/// the owner's order. `attended` is false when nobody asked for this run: a subscription login is
/// then used only if the owner lets unattended work use it.
pub fn next(cfg: &Config, store: &Store, out: &Out, attended: bool) -> Result<Option<Next>> {
    let open = open(cfg, store, out, attended)?;
    // Looked at last: it may open the keychain.
    Ok(open.into_iter().find(|(id, c)| id != SETTINGS || settings_ready(c)).map(|(id, _)| Next { name: name(store, &id), id }))
}

/// The accounts on another sign-in than `own`, the settings of one in use. Whether the model in Settings
/// has a key is left open ([`settings_ready`]).
pub(crate) fn others(cfg: &Config, store: &Store, own: &Config, attended: bool) -> Result<Vec<(String, Config)>> {
    open(cfg, store, &Out { login: login(own), vendor: vendor(own) }, attended)
}

/// Can the model in Settings be switched to? With an API key, only one the owner entered: a key that
/// happens to be in the environment was never given to Heron for this. It may open the keychain.
pub(crate) fn settings_ready(c: &Config) -> bool {
    if crate::cli_llm::is_cli_provider(c.llm.provider.trim()) || crate::llm::endpoint_is_local(&c.llm.base_url) {
        return true;
    }
    let entered = c.stored_api_key().map(|k| k.trim().to_string()).filter(|k| !k.is_empty());
    entered.is_some() && c.api_key() == entered
}

fn open(cfg: &Config, store: &Store, out: &Out, attended: bool) -> Result<Vec<(String, Config)>> {
    let mut ids = vec![SETTINGS.to_string()];
    ids.extend(accounts::list(store)?.into_iter().filter(|a| accounts::blocker(a).is_none()).map(|a| a.id));
    let all: Vec<(String, Config)> = ids.into_iter().map(|id| config(cfg, store, &id).map(|c| (id, c))).collect::<Result<_>>()?;
    let spent: Vec<String> = all.iter().filter(|(id, _)| accounts::limited_until(store, id).is_some()).map(|(_, c)| login(c)).chain([out.login.clone()]).collect();
    let mut open: Vec<(String, Config)> = all.into_iter().filter(|(_, c)| !spent.contains(&login(c)) && usable(c) && (attended || !accounts::subscription_held(c))).collect();
    open.sort_by_key(|(_, c)| vendor(c) == out.vendor);
    Ok(open)
}

/// Set up on this computer. Whether a CLI is signed in is known only once it is asked.
fn usable(cfg: &Config) -> bool {
    match crate::cli_llm::spec_for(cfg.llm.provider.trim()) {
        Some(spec) => crate::cli_llm::resolve_binary(spec.binary, &cfg.llm.cli_command).is_some(),
        None => !crate::llm::is_demo(cfg),
    }
}

fn cover_key(session: &str) -> String {
    format!("session_covering:{session}")
}

/// Move a conversation from `from`, which is at its limit, to `to`, and remember where it belongs.
pub fn hand_over(store: &Store, session: &str, from: &str, to: &str) -> Result<()> {
    let bound = accounts::session_account(store, session)?.unwrap_or_default();
    // On a second move the first home stays the home.
    let (home, limited) = covering(store, session)?.map_or((bound, from.to_string()), |c| (c.0, c.1));
    accounts::bind_session(store, session, to)?;
    store.kv_set(&cover_key(session), &serde_json::to_string(&(home, limited, to))?)
}

/// Its own binding, the account that was at its limit, and the one standing in.
fn covering(store: &Store, session: &str) -> Result<Option<(String, String, String)>> {
    Ok(store.kv_read(&cover_key(session))?.and_then(|raw| serde_json::from_str(&raw).ok()))
}

/// Before a turn: back to the conversation's own account once that has room again.
pub fn settle(store: &Store, session: &str) -> Result<()> {
    let Some((home, limited, stand_in)) = covering(store, session)? else { return Ok(()) };
    // Someone chose another account since: theirs stays.
    let moved = accounts::session_account(store, session)?.as_deref() != Some(stand_in.as_str());
    if !moved && accounts::limited_until(store, &limited).is_some() {
        return Ok(());
    }
    if !moved {
        // An account removed meanwhile leaves the conversation on its agent's own.
        accounts::bind_session(store, session, &home).or_else(|_| accounts::bind_session(store, session, ""))?;
    }
    store.kv_delete(&cover_key(session))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::accounts::Draft;

    fn setup() -> (tempfile::TempDir, Config, Store) {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().into(), ..Default::default() };
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = "http://localhost:9/v1".into();
        // Keys go to the test vault, not this computer's own key store.
        cfg.ensure_home().unwrap();
        cfg.enroll_test_vault();
        (dir, cfg, Store::in_memory().unwrap())
    }

    fn add(cfg: &Config, store: &Store, name: &str, provider: &str, url: &str) -> String {
        let key = (!url.is_empty()).then(|| "k".to_string());
        accounts::create(cfg, store, &Draft { name: name.into(), provider: provider.into(), model: "m".into(), base_url: url.into(), key, ..Default::default() }).unwrap().id
    }

    #[test]
    fn another_company_takes_over_first_and_a_spent_login_never_does() {
        let (_dir, mut cfg, store) = setup();
        cfg.llm.base_url = "demo".into();
        let claude = add(&cfg, &store, "Claude key", "anthropic", "https://api.anthropic.com");
        let gpt = add(&cfg, &store, "ChatGPT", "http", "https://api.openai.com/v1");
        let out = Out::tool("claude-cli");
        let picked = |out: &Out| next(&cfg, &store, out, true).unwrap().map(|n| n.id);
        assert_eq!(picked(&out), Some(gpt.clone()));
        let until = crate::util::now_ts() + 600;
        accounts::note_limited(&store, &gpt, until).unwrap();
        assert_eq!(picked(&out), Some(claude.clone()), "a Claude API key is another login than the subscription");
        accounts::note_limited(&store, &claude, until).unwrap();
        assert_eq!(picked(&out), None);
    }

    #[test]
    fn accounts_on_one_login_run_out_together_and_unattended_work_skips_subscriptions() {
        let (_dir, mut cfg, store) = setup();
        cfg.llm.provider = "codex-cli".into();
        cfg.llm.cli_command = std::env::current_exe().unwrap().to_string_lossy().into();
        add(&cfg, &store, "Codex too", "codex-cli", "");
        assert_eq!(next(&cfg, &store, &Out::tool("codex-cli"), true).unwrap(), None, "the same login as the tool that ran out");
        let out = Out::tool("claude-cli");
        assert_eq!(next(&cfg, &store, &out, true).unwrap().unwrap().id, SETTINGS);
        assert_eq!(next(&cfg, &store, &out, false).unwrap(), None);
        cfg.llm.allow_unattended_subscription = true;
        assert_eq!(next(&cfg, &store, &out, false).unwrap().unwrap().id, SETTINGS);
        accounts::note_limited(&store, SETTINGS, crate::util::now_ts() + 600).unwrap();
        assert_eq!(next(&cfg, &store, &out, true).unwrap(), None, "the account shares the spent login");
    }

    #[test]
    fn a_conversation_goes_home_when_its_account_has_room_and_a_choice_since_stays() {
        let (_dir, cfg, store) = setup();
        let [a, b, c] = ["A", "B", "C"].map(|n| add(&cfg, &store, n, "http", "https://example.com/v1"));
        let at = |id: &str| accounts::session_account(&store, id).unwrap();
        accounts::bind_session(&store, "s", &a).unwrap();
        accounts::note_limited(&store, &a, crate::util::now_ts() + 600).unwrap();
        hand_over(&store, "s", &a, &b).unwrap();
        hand_over(&store, "s", &b, &c).unwrap();
        settle(&store, "s").unwrap();
        assert_eq!(at("s"), Some(c.clone()), "still limited");
        accounts::clear_limit(&store, &a).unwrap();
        settle(&store, "s").unwrap();
        assert_eq!(at("s"), Some(a.clone()));

        hand_over(&store, "t", SETTINGS, &b).unwrap();
        accounts::bind_session(&store, "t", &c).unwrap();
        settle(&store, "t").unwrap();
        assert_eq!(at("t"), Some(c));
    }
}

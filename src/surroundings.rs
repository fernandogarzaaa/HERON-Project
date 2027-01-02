//! What Heron knows about where it runs: the model that answers, this computer, where the owner is
//! writing from, what is connected, and what is switched off with the way to switch it on. It only
//! reads, and it names no key. [`crate::self_model::describe`] adds [`lines`] to its report, and
//! every turn's prompt carries [`model`] and [`speaking_from`].

use crate::cli_llm::spec_for;
use crate::config::Config;
use crate::self_model::{line, Ask, Line};
use crate::store::Store;
use crate::util::preview;

/// A name someone else may have written, on one line and short.
fn name(text: &str) -> String {
    preview(text, 60)
}

/// The names, or in a private report only how many there are.
fn listed(names: Vec<String>, private: bool) -> String {
    const SHOWN: usize = 12;
    if private {
        return names.len().to_string();
    }
    let more = names.len().saturating_sub(SHOWN);
    let shown = names.into_iter().take(SHOWN).collect::<Vec<_>>().join(", ");
    if more > 0 { format!("{shown} and {more} more") } else { shown }
}

/// A model's name for a sentence. A model file on this computer is shown without its folder.
fn model_name(model: &str) -> String {
    let model = model.trim();
    let is_path = model.starts_with(['/', '~']) || model.contains('\\');
    name(if is_path { model.rsplit(['/', '\\']).next().unwrap_or(model) } else { model })
}

/// The model `cfg` answers with, whose it is and how Heron signs in to it. `model` stands in for the
/// one in the settings when a conversation is pinned to another.
fn model_words(cfg: &Config, model: Option<&str>) -> String {
    if crate::llm::is_demo(cfg) {
        return "the built-in demo, which is no real model. A model is chosen in Settings › AI accounts".into();
    }
    let provider = cfg.llm.provider.trim();
    let company = crate::accounts::company(provider, &cfg.llm.base_url);
    if let Some(spec) = spec_for(provider) {
        let app = spec.display_name.split(" (").next().unwrap_or(spec.id);
        let model = match model.unwrap_or(&cfg.llm.cli_model).trim() {
            "" => "the default model".to_string(),
            m => model_name(m),
        };
        return format!("{model} from {}, through {app} on this computer and its own sign-in", company.unwrap_or_else(|| app.into()));
    }
    let model = model_name(model.unwrap_or(&cfg.llm.model));
    let model = if model.is_empty() { "a model that is not chosen yet".to_string() } else { model };
    match company {
        Some(company) => format!("{model} from {company}, through its API with a key"),
        None => format!("{model}, running on this computer"),
    }
}

/// The model that answers `session`. `cfg` is the turn's, which already stands for the model account
/// the conversation is bound to.
pub fn model(cfg: &Config, store: &Store, session: Option<&str>, private: bool) -> String {
    let bot = session.and_then(|s| crate::agents::bound_agent(store, s).ok().flatten());
    let pinned = bot.filter(|b| b.account.is_none() && cfg.llm.account.is_empty()).and_then(|b| b.model).filter(|m| crate::job_opts::check_model_pin(m).is_ok());
    let mut out = model_words(cfg, pinned.as_deref());
    if !cfg.llm.account.is_empty() {
        out.push_str(&account_called(store, &cfg.llm.account, private));
    }
    let fast = cfg.llm.fast_model.trim();
    if pinned.is_none() && !fast.is_empty() && fast != cfg.llm.model && !cfg.agent.routing.eq_ignore_ascii_case("off") {
        out.push_str(&format!(". Short, simple requests go to {}", model_name(fast)));
    }
    out
}

/// The owner's name for an account, which a private report leaves out.
fn account_called(store: &Store, id: &str, private: bool) -> String {
    if private {
        return String::new();
    }
    crate::accounts::get(store, id).map(|a| format!(" (the account called {})", name(&a.name))).unwrap_or_default()
}

/// Where the person this turn answers is. None when nobody is there: a schedule's run, or work Heron
/// began by itself.
pub fn speaking_from(store: &Store, session: &str, from_phone: bool) -> Option<&'static str> {
    if from_phone {
        return Some("their paired phone, away from this computer or beside it");
    }
    match store.session_origin(session).as_deref() {
        Some("telegram") => Some("Telegram"),
        Some("talk" | "desk") => Some("this computer, out loud"),
        // A conversation begun on the phone and gone on with here is a turn at this computer.
        Some("user" | "phone") => Some("this computer"),
        _ => None,
    }
}

fn computer(private: bool) -> String {
    let system = match std::env::consts::OS {
        "macos" => "macOS",
        "windows" => "Windows",
        "linux" => "Linux",
        other => other,
    };
    let version = crate::crash_reports::os_version();
    let chip = match std::env::consts::ARCH {
        "aarch64" if cfg!(target_os = "macos") => "Apple silicon",
        "x86_64" if cfg!(target_os = "macos") => "Intel",
        other => other,
    };
    let cores = std::thread::available_parallelism().map(|n| format!(", {n} cores")).unwrap_or_default();
    let called = if private { String::new() } else { format!("{}: ", name(&crate::phones::computer_name())) };
    format!("I run on this computer ({called}{system} {version}, {chip}{cores}).")
}

/// What is off, and where it goes on. `my_settings` names the ones Heron can switch when asked.
fn switched_off(cfg: &Config) -> Vec<&'static str> {
    let a = &cfg.agent;
    let mut off = vec![];
    let mut say = |is_off: bool, what: &'static str| {
        if is_off {
            off.push(what);
        }
    };
    say(!a.ambient_context, "noticing which files change in the working folder (my_settings: notice_activity)");
    say(!a.reflect, "thinking over what I noticed (my_settings: reflect)");
    say(a.proactive == "off", "offering work by myself (my_settings: proactive)");
    say(!a.morning_brief, "the morning brief (my_settings: morning_brief)");
    say(!a.watch_urgent_mail, "alerts for urgent mail (my_settings: watch_urgent_mail)");
    say(!a.wake_word, "listening for the wake phrase (my_settings: wake_word)");
    say(!a.agent_link, "the camera and hands-free talk at the desk (Settings › Agent Link)");
    say(cfg!(target_os = "macos") && !cfg.computer.enabled, "using other apps on this Mac ([computer] enabled in config.toml)");
    say(crate::evolution::own_change::checkout(cfg).is_none(), "changing my own code: no copy of it is set on this computer (the Evolution page)");
    say(crate::browser::find(cfg).is_none(), "browsing in a real browser: none was found on this computer");
    off
}

/// The lines [`crate::self_model::describe`] adds. In a private report they hold counts and kinds only.
pub fn lines(cfg: &Config, store: &Store, ask: Ask<'_>) -> Vec<Line> {
    let mut out = vec![];
    out.push(line("model", format!("I answer with {}.", model(cfg, store, ask.session, ask.private)), "settings", "model", None));
    if let Some(now) = crate::llm::standby::acting() {
        let called = account_called(store, &now.account, ask.private);
        out.push(line("model", format!("Right now {} answers instead{called}, because the chosen account could not.", model_name(&now.model)), "accounts", "acting", None));
    }
    if let Ok(accounts) = crate::accounts::list(store) {
        let others: Vec<String> = accounts.iter().filter(|a| a.id != cfg.llm.account).map(|a| name(&a.name)).collect();
        if !others.is_empty() {
            out.push(line("model", format!("Other model accounts connected: {}.", listed(others, ask.private)), "accounts", "list", None));
        }
    }
    out.push(line("computer", computer(ask.private), "computer", std::env::consts::OS, None));
    if let Some(from) = ask.session.and_then(|s| speaking_from(store, s, ask.from_phone)) {
        out.push(line("you", format!("The user is writing from {from}."), "session", ask.session.unwrap_or_default(), None));
    }

    let apps: Vec<String> = crate::connect::Hub::new(cfg).ready().iter().map(|a| name(&a.full_name())).collect();
    let servers: Vec<String> = cfg.mcp.servers.keys().filter(|s| store.kv_get(&format!("mcp_off:{s}")).is_none()).map(|s| name(s)).collect();
    let plugins: Vec<String> = crate::plugins::installed(&cfg.home).iter().filter(|p| p.enabled).map(|p| name(&p.name)).collect();
    for (what, names, id) in [("Connected apps", apps, "apps"), ("Tool servers", servers, "mcp"), ("Plugins", plugins, "plugins")] {
        let text = if names.is_empty() { format!("{what}: none.") } else { format!("{what}: {}.", listed(names, ask.private)) };
        out.push(line("connected", text, "connections", id, None));
    }
    let sources = crate::sources::connected_summary(store);
    if !sources.is_empty() {
        out.push(line("connected", format!("I can look things up in: {sources}."), "connections", "sources", None));
    }
    let phones: Vec<String> = crate::phones::list(store).unwrap_or_default().iter().map(|p| name(&p.name)).collect();
    let computers: Vec<String> = crate::computers::all(store).unwrap_or_default().iter().map(|c| name(&c.name)).collect();
    for (what, names, id) in [("Paired phones", phones, "phones"), ("Other computers I may use", computers, "computers")] {
        let text = if names.is_empty() { format!("{what}: none.") } else { format!("{what}: {}.", listed(names, ask.private)) };
        out.push(line("devices", text, "devices", id, None));
    }

    if let Some(policy) = store.live_policy() {
        if policy.unrestricted() {
            out.push(line("mode", "Unrestricted mode is on: in conversations the user types at this computer I ask only before paying, signing in with a saved login and a few other things, and commands run without the sandbox. Phones, chats, jobs and other bots keep the usual rules. The user turns it off in Settings › Permissions.".into(), "policy", "unrestricted", None));
        }
        let off: Vec<String> = policy.deny_rules().iter().filter_map(|r| r.strip_suffix(":*")).map(name).collect();
        let text = if off.is_empty() { "No tool is switched off.".to_string() } else { format!("Tools the user switched off: {}. They can switch one on in Settings, or tell me to ask for it.", listed(off, ask.private)) };
        out.push(line("off", text, "policy", "never", None));
    }
    out.extend(crate::own_code::lines(cfg, store, ask));
    // What is off is read as it is now: a setting may have changed since this turn began.
    let live = store.live_app().map(|app| app.cfg());
    let off = switched_off(live.as_deref().unwrap_or(cfg));
    if !off.is_empty() {
        out.push(line("off", format!("Not in use now: {}.", off.join("; ")), "settings", "features", None));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::self_model::{describe, render};

    fn setup() -> (tempfile::TempDir, Config, Store) {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.llm.provider = "anthropic".into();
        cfg.llm.base_url = "https://api.anthropic.com".into();
        cfg.llm.model = "claude-opus-5-6".into();
        (dir, cfg, Store::in_memory().unwrap())
    }

    #[test]
    fn the_report_names_the_model_and_whose_it_is() {
        let (_d, cfg, store) = setup();
        let text = render(&describe(&cfg, &store, Ask::default()));
        assert!(text.contains("I answer with claude-opus-5-6 from Anthropic, through its API with a key"), "{text}");
    }

    #[test]
    fn a_subscription_and_a_local_model_are_told_apart_from_a_key() {
        let (_d, mut cfg, store) = setup();
        cfg.llm.provider = "claude-cli".into();
        assert!(model(&cfg, &store, None, false).contains("the default model from Anthropic, through Claude Code on this computer"), "{}", model(&cfg, &store, None, false));
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = "http://localhost:11434/v1".into();
        cfg.llm.model = "/Users/dana/models/llama.gguf".into();
        assert_eq!(model(&cfg, &store, None, false), "llama.gguf, running on this computer");
    }

    #[test]
    fn a_fast_model_is_named_only_while_it_is_used() {
        let (_d, mut cfg, store) = setup();
        cfg.llm.fast_model = "claude-haiku-5-5".into();
        cfg.agent.routing = "auto".into();
        assert!(model(&cfg, &store, None, false).ends_with("Short, simple requests go to claude-haiku-5-5"));
        cfg.agent.routing = "off".into();
        assert!(!model(&cfg, &store, None, false).contains("haiku"));
    }

    #[test]
    fn it_knows_whether_the_user_is_on_the_phone_or_here() {
        let (_d, _, store) = setup();
        let (typed, phone, job) = (store.create_session("", "user").unwrap(), store.create_session("", "phone").unwrap(), store.create_session("", "schedule").unwrap());
        assert_eq!(speaking_from(&store, &typed, false), Some("this computer"));
        assert!(speaking_from(&store, &typed, true).unwrap().contains("phone"));
        assert_eq!(speaking_from(&store, &phone, false), Some("this computer"));
        assert_eq!(speaking_from(&store, &job, false), None);
    }

    #[test]
    fn a_private_report_counts_and_names_nothing() {
        let (_d, mut cfg, store) = setup();
        crate::phones::add(&store, "Dana's iPhone").unwrap();
        cfg.mcp.servers.insert("payroll".into(), Default::default());
        let account = |name: &str| {
            let draft = crate::accounts::Draft { name: name.into(), provider: "http".into(), base_url: "http://127.0.0.1:9/v1".into(), model: "gpt-5".into(), ..Default::default() };
            crate::accounts::create(&cfg, &store, &draft).unwrap().id
        };
        let (chosen, stand_in) = (account("Acme work"), account("Globex home"));
        cfg.llm.account = chosen;
        let report = |ask: Ask| crate::llm::standby::standing_in(&stand_in, "gpt-5", || render(&describe(&cfg, &store, ask)));
        let open = report(Ask::default());
        assert!(["Dana's iPhone", "payroll", "Acme work", "Globex home"].iter().all(|n| open.contains(n)), "{open}");
        let private = report(Ask { private: true, ..Default::default() });
        assert!(private.contains("Right now gpt-5 answers instead, because"), "{private}");
        assert!(!private.contains("Acme") && !private.contains("Globex") && !private.contains("Dana") && !private.contains("payroll") && !private.contains(&crate::phones::computer_name()), "{private}");
        assert!(private.contains("Paired phones: 1."), "{private}");
    }

    #[test]
    fn what_is_off_says_how_it_goes_on() {
        let (_d, mut cfg, store) = setup();
        cfg.agent.morning_brief = false;
        let text = render(&describe(&cfg, &store, Ask::default()));
        assert!(text.contains("the morning brief (my_settings: morning_brief)"), "{text}");
        cfg.agent.morning_brief = true;
        assert!(!render(&describe(&cfg, &store, Ask::default())).contains("the morning brief"));
    }
}

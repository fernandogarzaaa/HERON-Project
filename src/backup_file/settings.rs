//! Which settings move to the other computer. What decides who may reach Heron, what it may do or
//! read, and which programs it starts stays as it is on each computer. The rest moves.

use crate::config::Config;
use anyhow::{Context, Result};
use regex::Regex;
use std::path::Path;
use std::sync::OnceLock;
use toml::{Table, Value};

/// The settings that move, by section. A setting that is not named here stays.
const CARRIED: [(&str, &[&str]); 5] = [
    (
        "agent",
        &[
            "name", "max_steps", "context_tokens", "auto_memory", "max_delegate_depth", "tool_timeout_secs", "max_tool_output_chars", "tool_output_offload_bytes",
            "tool_output_preview_lines", "browser_visible", "browser_minimized", "neural_memory", "proactive_interval_mins", "proactive_quiet_secs", "proactive_daily_cap",
            "proactive_open_cap", "background_tokens_per_day", "daily_token_limit", "monthly_token_limit", "routing", "thinking_effort", "max_repeats", "morning_brief", "morning_brief_at",
            "watch_next_meeting", "watch_calendar_conflicts", "watch_urgent_mail", "quiet_hours", "wake_phrase", "voice_engine", "voice_id", "read_replies_aloud",
            "urgent_senders", "code_mode", "model_context_limit", "handoff_threshold", "organism_max_iterations",
        ],
    ),
    ("llm", &["base_url", "model", "fallback_models", "switch_accounts", "fast_model", "deep_model", "embedding_model", "max_tokens", "request_timeout_secs", "max_retries", "provider", "cli_model", "thinking"]),
    ("sources", &["calendars"]),
    ("conversations", &["expire_after_days"]),
    ("axiom", &["enabled", "tools", "results", "history"]),
];

/// Settings that go in the file and that [`fit`] looks at one by one.
const JUDGED: [(&str, &str); 6] = [("agent", "workspace"), ("sources", "folders"), ("sources", "email"), ("mcp", "servers"), ("permissions", "ask"), ("permissions", "deny")];

/// What a backup says about an MCP server. Whether it is trusted and which folders it may use stay,
/// and [`without_keys`] takes the keys out of the rest.
const SERVER: [&str; 12] =
    ["command", "args", "env", "cwd", "transport", "url", "oauth_client_id", "oauth_scopes", "max_calls", "max_calls_per_window", "budget_window_secs", "max_output_bytes"];

/// What stands where a key was. It has no digit in it, so it is never taken for a key itself.
const ENTER_AGAIN: &str = "ENTER-AGAIN";

/// The variables that belong to one provider, which Heron never sends anywhere else.
const PROVIDER_KEYS: [&str; 3] = ["OPENROUTER_API_KEY", "OPENAI_API_KEY", "ANTHROPIC_API_KEY"];

fn get<'a>(from: &'a Table, section: &str, key: &str) -> Option<&'a Value> {
    from.get(section)?.as_table()?.get(key)
}

fn set(to: &mut Table, section: &str, key: &str, value: Option<Value>) {
    let part = to.entry(section).or_insert_with(|| Value::Table(Table::new()));
    if let Some(part) = part.as_table_mut() {
        match value {
            Some(value) => drop(part.insert(key.into(), value)),
            None => drop(part.remove(key)),
        }
    }
}

fn text<'a>(from: &'a Table, section: &str, key: &str) -> Option<&'a str> {
    get(from, section, key)?.as_str().filter(|t| !t.is_empty())
}

/// A settings file, empty when there is none. One that cannot be read is an error: taking it for
/// empty would lose this computer's rules.
pub fn read(at: &Path) -> Result<Table> {
    match std::fs::read_to_string(at) {
        Ok(text) => toml::from_str(&text).with_context(|| format!("the settings in {} cannot be read", at.display())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Table::new()),
        Err(e) => Err(e).with_context(|| format!("cannot read {}", at.display())),
    }
}

/// The part of the settings that goes into a backup file.
pub fn to_carry(all: &Table) -> Table {
    let mut out = Table::new();
    let named = CARRIED.iter().flat_map(|(section, keys)| keys.iter().map(move |key| (*section, *key)));
    for (section, key) in named.chain(JUDGED) {
        if let Some(value) = get(all, section, key) {
            set(&mut out, section, key, Some(value.clone()));
        }
    }
    if let Some(servers) = get(&out, "mcp", "servers").and_then(Value::as_table) {
        let servers = servers.iter().filter_map(|(name, server)| Some((name.clone(), Value::Table(without_keys(server.as_table()?))))).collect();
        set(&mut out, "mcp", "servers", Some(Value::Table(servers)));
    }
    out
}

/// An MCP server as it may go to another computer. The names of its variables stay, so that the owner
/// sees what to fill in; their values do not, since that is where such a program gets its key.
fn without_keys(server: &Table) -> Table {
    let mut out: Table = server.iter().filter(|(key, _)| SERVER.contains(&key.as_str())).map(|(k, v)| (k.clone(), v.clone())).collect();
    if let Some(env) = out.get_mut("env").and_then(Value::as_table_mut) {
        env.iter_mut().for_each(|(_, value)| *value = "".into());
    }
    if let Some(args) = out.get_mut("args").and_then(Value::as_array_mut) {
        let mut names_a_key = false;
        for arg in args {
            let Some(text) = arg.as_str().map(str::to_string) else { continue };
            // `--token abc` as two arguments.
            let is_option = text.starts_with('-');
            *arg = if names_a_key && !is_option { ENTER_AGAIN.into() } else { without_key(&text).into() };
            names_a_key = is_option && !text.contains('=') && key_named().is_match(&format!("{text}="));
        }
    }
    for part in ["command", "url"] {
        if let Some(text) = out.get(part).and_then(Value::as_str).map(without_key) {
            out.insert(part.into(), text.into());
        }
    }
    out
}

/// `token=`, `"apiKey": ` and the like, up to where the value starts.
fn key_named() -> &'static Regex {
    static NAMED: OnceLock<Regex> = OnceLock::new();
    NAMED.get_or_init(|| Regex::new(r#"(?i)(key|token|secret|passw|pwd|auth|credential|bearer)[\w-]*["']?\s*[:=]\s*["']?"#).unwrap())
}

/// One argument or address, with what looks like a key replaced. It rather takes out too much: the
/// owner is told what to enter again.
fn without_key(text: &str) -> String {
    static LONG: OnceLock<Regex> = OnceLock::new();
    let long = LONG.get_or_init(|| Regex::new(r"(?i)[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}|\w{20,}").unwrap());
    if let Some(named) = key_named().find(text).filter(|named| named.end() < text.len()) {
        return format!("{}{ENTER_AGAIN}", &text[..named.end()]);
    }
    if crate::util::redact_secrets(text) != text {
        return ENTER_AGAIN.into();
    }
    let mut text = text.to_string();
    // The name and password in `https://name:password@host`.
    if let Some(start) = text.find("://").map(|at| at + 3) {
        let end = text[start..].find(['/', '?', '#']).map_or(text.len(), |at| start + at);
        if let Some(at) = text[start..end].rfind('@') {
            text.replace_range(start..start + at, ENTER_AGAIN);
        }
    }
    // A path to a file may have a long name in it.
    if text.starts_with(['/', '~']) {
        return text;
    }
    let random = |part: &str| part.contains(|c: char| c.is_ascii_digit()) && part.contains(|c: char| c.is_alphabetic());
    long.replace_all(&text, |found: &regex::Captures| if random(&found[0]) { ENTER_AGAIN.to_string() } else { found[0].to_string() }).into_owned()
}

/// Whether something has to be entered before this server works again.
fn needs_keys(server: &Table) -> bool {
    let left_out = |value: &Value| value.as_str().is_some_and(|text| text.contains(ENTER_AGAIN));
    server.get("env").and_then(Value::as_table).is_some_and(|env| !env.is_empty())
        || server.get("args").and_then(Value::as_array).is_some_and(|args| args.iter().any(left_out))
        || ["command", "url"].iter().any(|part| server.get(*part).is_some_and(left_out))
}

/// The settings for this computer, and what the owner should know about them.
pub struct Fitted {
    pub notes: Vec<String>,
    /// MCP servers that came with the backup. They start programs, so they stay off at first.
    pub apps: Vec<String>,
}

/// Bring the settings in `from` together with the ones of this computer, and write them to
/// `into/config.toml`. The result is checked: Heron can start with it.
pub fn fit(cfg: &Config, from: &Path, into: &Path) -> Result<Fitted> {
    let theirs = read(from)?;
    let here = read(&cfg.home.join("config.toml"))?;
    let mut new = here.clone();
    let (mut notes, mut apps, mut keyless) = (vec![], vec![], vec![]);
    for (section, keys) in CARRIED {
        for key in keys {
            set(&mut new, section, key, get(&theirs, section, key).cloned());
        }
    }
    if super::copied_voice(text(&theirs, "agent", "voice_engine").unwrap_or(""), text(&theirs, "agent", "voice_id").unwrap_or("")) {
        for key in ["voice_engine", "voice_id"] {
            set(&mut new, "agent", key, get(&here, "agent", key).cloned());
        }
    }
    // A rule that asks or refuses only ever makes Heron more careful, so both computers' count.
    for key in ["ask", "deny"] {
        let mut rules = get(&here, "permissions", key).and_then(Value::as_array).cloned().unwrap_or_default();
        for rule in get(&theirs, "permissions", key).and_then(Value::as_array).into_iter().flatten() {
            if !rules.contains(rule) {
                rules.push(rule.clone());
            }
        }
        if !rules.is_empty() {
            set(&mut new, "permissions", key, Some(Value::Array(rules)));
        }
    }
    if let (None, Some(folder)) = (text(&here, "agent", "workspace"), text(&theirs, "agent", "workspace")) {
        if Path::new(folder).is_dir() {
            set(&mut new, "agent", "workspace", Some(folder.into()));
            notes.push(format!("Heron works in {folder}, as on the other computer."));
        } else {
            notes.push(format!("The working folder {folder} is not on this computer, so Heron uses its usual one."));
        }
    }
    if get(&here, "sources", "email").is_none() {
        set(&mut new, "sources", "email", get(&theirs, "sources", "email").cloned());
    }
    let read_there: Vec<&str> = get(&theirs, "sources", "folders").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).collect();
    if !read_there.is_empty() && get(&here, "sources", "folders").and_then(Value::as_array).is_none_or(|f| f.is_empty()) {
        notes.push(format!("On the other computer Heron looked things up in {}. Add the folders in Settings if it should here too.", read_there.join(", ")));
    }
    let mut servers = get(&here, "mcp", "servers").and_then(Value::as_table).cloned().unwrap_or_default();
    for (name, server) in get(&theirs, "mcp", "servers").and_then(Value::as_table).into_iter().flatten() {
        let (false, Some(server)) = (servers.contains_key(name), server.as_table()) else { continue };
        let server = without_keys(server);
        if needs_keys(&server) {
            keyless.push(name.clone());
        }
        servers.insert(name.clone(), Value::Table(server));
        apps.push(name.clone());
    }
    if !apps.is_empty() {
        set(&mut new, "mcp", "servers", Some(Value::Table(servers)));
        notes.push(format!("These MCP servers came along and stay off until you turn them on: {}.", apps.join(", ")));
    }
    if !keyless.is_empty() {
        notes.push(format!("Keys do not move with a backup. Enter the ones of these MCP servers again in config.toml before you turn them on: {}.", keyless.join(", ")));
    }

    let write = |new: &Table| -> Result<Config> {
        std::fs::write(into.join("config.toml"), toml::to_string(new)?)?;
        let mut read = Config::read_saved(into).context("the settings in the backup do not fit this version of Heron")?;
        read.home = cfg.home.clone();
        Ok(read)
    };
    let saved = write(&new)?;
    if key_would_move(&Config::read_saved(&cfg.home)?, &saved) || crate::llm::build_with_store(&saved, None).is_err() {
        match here.get("llm") {
            Some(llm) => drop(new.insert("llm".into(), llm.clone())),
            None => drop(new.remove("llm")),
        }
        notes.push("Heron keeps the model of this computer. The one in the backup needs to be set up here first, in Settings.".into());
        write(&new)?;
    }
    Ok(Fitted { notes, apps })
}

/// Whether a key saved on this computer for one server would now be sent to another.
fn key_would_move(now: &Config, new: &Config) -> bool {
    let set = |name: &str| std::env::var(name).is_ok_and(|v| !v.trim().is_empty());
    crate::accounts::origin(&now.llm.base_url) != crate::accounts::origin(&new.llm.base_url)
        && (set("HERON_API_KEY") || (!PROVIDER_KEYS.contains(&new.llm.api_key_env.as_str()) && set(&new.llm.api_key_env)) || new.stored_api_key().is_some())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// What stays, so that a new setting has to be put on one side or the other.
    const STAYS: &[&str] = &[
        "agent.crash_reports", "agent.keep_working",
        "llm.api_key_env", "llm.key_saved_for", "llm.env_key_for", "llm.cli_command", "llm.cli_config_dir", "llm.cli_allow_agent_tools", "llm.cli_allow_api_key", "llm.allow_unattended_subscription", "llm.cli_args", "llm.cli_subscription",
        "agent.notify_command", "agent.shell", "agent.shell_backend", "agent.shell_env", "agent.sandbox", "agent.browser", "agent.copies_dir", "agent.ambient_context", "agent.reflect",
        "agent.call_morning", "agent.call_morning_at", "agent.call_weekends", "agent.call_waiting", "agent.call_mail",
        "agent.proactive", "agent.proactive_allow", "agent.proactive_sources", "agent.egress", "agent.egress_allow", "agent.deny_local_ports", "agent.work_folders", "agent.ask_outside_sandbox", "agent.local_reviewer", "agent.wake_word",
        "agent.run_snapshots", "agent.agent_link", "agent.link_owner_verdict", "agent.espeak_path",
        "permissions.mode", "permissions.daemon_mode", "permissions.allow", "permissions.unrestricted", "permissions.unrestricted_for_secs", "permissions.unrestricted_until", "server.*", "mcp.trusted", "telegram.*", "computer.*", "evolution.*", "inherit.*",
        "trace.otlp_endpoint",
    ];

    #[test]
    fn every_part_of_an_mcp_server_moves_or_stays_on_purpose() {
        let Value::Table(all) = Value::try_from(crate::config::McpServerConfig::default()).unwrap() else { panic!() };
        for key in all.keys() {
            assert!(SERVER.contains(&key.as_str()) != ["trust", "read", "write"].contains(&key.as_str()), "does `{key}` move with a backup?");
        }
    }

    #[test]
    fn keys_of_mcp_servers_are_taken_out() {
        for (from, to) in [
            ("--api-key=abc", "--api-key=ENTER-AGAIN"),
            ("Authorization: Bearer abc", "Authorization: ENTER-AGAIN"),
            (r#"{"token": "abc"}"#, r#"{"token": "ENTER-AGAIN"#),
            ("https://me:abc@host.example/mcp", "https://ENTER-AGAIN@host.example/mcp"),
            ("https://host.example/s/a1b2c3d4e5f6a7b8c9d0e1f2/mcp", "https://host.example/s/ENTER-AGAIN/mcp"),
            ("https://host.example/6f1c2a90-1111-4222-8333-944455566677/mcp", "https://host.example/ENTER-AGAIN/mcp"),
            ("https://host.example/mcp?apiKey=abc", "https://host.example/mcp?apiKey=ENTER-AGAIN"),
            ("ghp_abcdefghijklmnopqrstuvwxyzabcdefghij", "ENTER-AGAIN"),
            ("@modelcontextprotocol/server-filesystem@2025.11.25", "@modelcontextprotocol/server-filesystem@2025.11.25"),
            ("/Users/me/Documents", "/Users/me/Documents"),
            ("https://mcp.example.com/mcp", "https://mcp.example.com/mcp"),
        ] {
            assert_eq!(without_key(from), to);
            assert_eq!(without_key(to), to, "and once is enough");
        }
        let server: Table = toml::from_str("command = \"npx\"\nargs = [\"-y\", \"--token\", \"abc\", \"--key\", \"--port\", \"80\"]\nheaders = \"abc\"\nenv = { A = \"abc\" }").unwrap();
        let moved = without_keys(&server);
        assert_eq!(moved, toml::from_str("command = \"npx\"\nargs = [\"-y\", \"--token\", \"ENTER-AGAIN\", \"--key\", \"--port\", \"80\"]\nenv = { A = \"\" }").unwrap());
        assert!(needs_keys(&moved) && !needs_keys(&toml::from_str("command = \"npx\"\nargs = [\"-y\"]").unwrap()));
    }

    #[test]
    fn a_trace_export_address_does_not_move_with_a_backup() {
        let all: Table = toml::from_str("[trace]\notlp_endpoint = \"http://127.0.0.1:4318/v1/traces\"\n").unwrap();
        let carried = to_carry(&all);
        assert!(carried.get("trace").is_none(), "{carried:?}");
    }

    #[test]
    fn every_setting_either_moves_or_stays_on_purpose() {
        let mut all = Config::default();
        // Left out of the file while they are the default.
        all.computer.enabled = true;
        all.llm.env_key_for = "https://x y".into();
        all.conversations.expire_after_days = 1;
        all.evolution.auto_draft = false;
        all.inherit.enabled = true;
        all.axiom.enabled = false;
        all.trace.otlp_endpoint = "http://127.0.0.1:4318/v1/traces".into();
        all.sources.email = Some(Default::default());
        let Value::Table(all) = Value::try_from(&all).unwrap() else { panic!() };
        for (section, part) in &all {
            for key in part.as_table().unwrap().keys() {
                let moves = CARRIED.iter().any(|(s, keys)| s == section && keys.contains(&key.as_str())) || JUDGED.contains(&(section, key));
                let stays = STAYS.contains(&format!("{section}.{key}").as_str()) || STAYS.contains(&format!("{section}.*").as_str());
                assert!(moves != stays, "does `{section}.{key}` move with a backup? Name it in CARRIED, or in STAYS when it lets Heron do, read or start something");
            }
        }
    }
}

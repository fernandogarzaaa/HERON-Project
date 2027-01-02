//! AI models that run on this computer, in Ollama or LM Studio. Heron looks for both by itself, so the
//! owner only picks a model. What is asked here stays on this computer, and no key is ever sent.

use crate::accounts::{self, Account, Draft, Preset};
use crate::{config::Config, store::Store};
use anyhow::{bail, Context, Result};
use serde_json::{json, Value};
use std::time::Duration;

/// The presets that run here.
const HERE: [&str; 2] = ["ollama", "lmstudio"];
/// How much text at once a model needs to hold Heron's instructions, its tools and a conversation.
/// Ollama gives a model 4,096 tokens on most Macs and silently drops what does not fit.
const WINDOW: u64 = 32_768;
/// What the instructions, the tools and the reply take of it. The conversation has the rest.
const BESIDE_THE_CONVERSATION: u64 = 20_000;
/// The start of the names Heron gives its own settings of an Ollama model.
const OWN: &str = "heron-";

/// An app for local models, as Settings shows it.
#[derive(Debug, Clone, PartialEq, serde::Serialize)]
pub struct Server {
    pub id: &'static str,
    pub name: &'static str,
    pub running: bool,
    /// The models that can do Heron's work, as the app orders them.
    pub models: Vec<String>,
    /// It runs, and has models, but none that can use tools.
    pub no_tools: bool,
    /// The one Heron itself uses now.
    pub in_use: Option<String>,
}

fn here() -> impl Iterator<Item = &'static Preset> {
    accounts::PRESETS.iter().filter(|p| HERE.contains(&p.id))
}

/// "Ollama (this computer)" without what the page around it already says.
fn short(preset: &Preset) -> &'static str {
    preset.name.split(" (").next().unwrap_or(preset.name)
}

/// What runs here now.
pub async fn look(cfg: &Config) -> Vec<Server> {
    futures_util::future::join_all(here().map(|p| look_at(cfg, p))).await
}

async fn look_at(cfg: &Config, preset: &'static Preset) -> Server {
    let found = models_of(preset).await;
    let in_use = (cfg.llm.provider.trim() == "http" && accounts::origin(&cfg.llm.base_url) == accounts::origin(preset.base_url)).then(|| theirs(&cfg.llm.model).to_string());
    let no_tools = matches!(&found, Ok((models, true)) if models.is_empty());
    Server { id: preset.id, name: short(preset), running: found.is_ok(), models: found.map(|f| f.0).unwrap_or_default(), no_tools, in_use }
}

/// The owner's name for a model that Heron keeps settings of its own for.
fn theirs(model: &str) -> &str {
    model.strip_prefix(OWN).unwrap_or(model)
}

fn root(preset: &Preset) -> &str {
    preset.base_url.trim_end_matches("/v1")
}

/// Nothing leaves this computer: no proxy, and no redirect.
fn client(wait: Duration) -> Result<reqwest::Client> {
    Ok(reqwest::Client::builder().no_proxy().redirect(reqwest::redirect::Policy::none()).connect_timeout(Duration::from_secs(1)).timeout(wait).build()?)
}

async fn ask(url: String, body: Option<Value>, wait: Duration) -> Result<Value> {
    let client = client(wait)?;
    let request = match &body {
        Some(body) => client.post(url).json(body),
        None => client.get(url),
    };
    let answer = request.send().await.map_err(|e| anyhow::anyhow!("It did not answer: {}", e.without_url()))?;
    let status = answer.status();
    let said: Value = answer.json().await.unwrap_or(Value::Null);
    if !status.is_success() {
        bail!("It answered {}. {}", status.as_u16(), said["error"].as_str().unwrap_or_default().chars().take(300).collect::<String>());
    }
    Ok(said)
}

const QUICK: Duration = Duration::from_secs(3);
/// A large model is read from the disk before it answers.
const LOADING: Duration = Duration::from_secs(300);

/// The models that can do Heron's work, and whether the app has any at all.
async fn models_of(preset: &Preset) -> Result<(Vec<String>, bool)> {
    let (rows, can): (Vec<Value>, Vec<Option<bool>>) = if preset.id == "ollama" {
        let said = ask(format!("{}/api/tags", root(preset)), None, QUICK).await?;
        let rows: Vec<Value> = said["models"].as_array().context("It did not list its models.")?.iter().filter(|m| runs_here(m) && !name_of(m).starts_with(OWN)).take(100).cloned().collect();
        let can = futures_util::future::join_all(rows.iter().map(|m| async move {
            if let Some(known) = tools(&m["capabilities"]) {
                return Some(known);
            }
            let about = ask(format!("{}/api/show", root(preset)), Some(json!({"model": name_of(m)})), QUICK).await.ok()?;
            tools(&about["capabilities"])
        }))
        .await;
        (rows, can)
    } else {
        // The list with what each model can do is LM Studio's own. Older versions have only the plain one.
        let said = match ask(format!("{}/api/v0/models", root(preset)), None, QUICK).await {
            Ok(said) if said["data"].is_array() => said,
            _ => ask(format!("{}/models", preset.base_url), None, QUICK).await?,
        };
        let rows: Vec<Value> = said["data"].as_array().context("It did not list its models.")?.iter().filter(|m| m["type"].as_str().is_none_or(|t| matches!(t, "llm" | "vlm"))).take(100).cloned().collect();
        let can = rows.iter().map(|m| tools(&m["capabilities"])).collect();
        (rows, can)
    };
    let any = !rows.is_empty();
    // An app that doesn't say what a model can do gets the benefit of the doubt: using it tries it first.
    let names = rows.iter().zip(can).filter(|(_, can)| can.unwrap_or(true)).map(|(m, _)| name_of(m).to_string()).filter(|m| crate::job_opts::check_model_pin(m).is_ok()).collect();
    Ok((accounts::for_chat(names), any))
}

fn name_of(row: &Value) -> &str {
    row["name"].as_str().or_else(|| row["id"].as_str()).unwrap_or_default()
}

/// Ollama also lists models that run on its maker's servers. Those are not on this computer.
fn runs_here(row: &Value) -> bool {
    let named = |k: &str| row[k].as_str().is_some_and(|v| !v.is_empty());
    !named("remote_host") && !named("remote_model") && !name_of(row).ends_with("cloud")
}

fn tools(capabilities: &Value) -> Option<bool> {
    capabilities.as_array().map(|all| all.iter().filter_map(Value::as_str).any(|c| matches!(c, "tools" | "tool_use")))
}

/// Have a model here answer once, and keep it as an account. One that does not answer leaves no account behind.
pub async fn connect(cfg: &Config, store: &Store, id: &str, model: &str) -> Result<Account> {
    let preset = here().find(|p| p.id == id).context("Pick Ollama or LM Studio.")?;
    connect_at(cfg, store, preset, model).await
}

async fn connect_at(cfg: &Config, store: &Store, preset: &Preset, model: &str) -> Result<Account> {
    let app = short(preset);
    let (models, _) = models_of(preset).await.map_err(|_| anyhow::anyhow!("{app} isn't running. Open it, then try again."))?;
    let model = model.trim();
    if !models.iter().any(|m| m == model) {
        bail!("{app} no longer has {model}. Pick another model.");
    }
    let (used, window) = if preset.id == "ollama" { with_room(preset, model).await? } else { (model.to_string(), None) };
    let known = accounts::list(store)?.into_iter().find(|a| a.provider == preset.provider && a.base_url == preset.base_url && a.model == used);
    let account = match &known {
        Some(account) => account.clone(),
        None => {
            let name: String = format!("{app}: {model}").chars().take(56).collect();
            let taken = accounts::list(store)?;
            let name = (1..).map(|n| if n == 1 { name.clone() } else { format!("{name} {n}") }).find(|n| !taken.iter().any(|a| a.name.eq_ignore_ascii_case(n))).unwrap_or(name);
            accounts::create(cfg, store, &Draft { name, provider: preset.provider.into(), model: used.clone(), base_url: preset.base_url.into(), ..Default::default() })?
        }
    };
    if let Err(e) = accounts::answers(cfg, store, &account).await {
        if known.is_none() {
            accounts::remove(cfg, store, &account.id)?;
        }
        bail!("{model} did not answer, so nothing was changed. {e:#}");
    }
    let window = match window {
        Some(w) => Some(w),
        None => loaded_in_lm_studio(preset, model).await,
    };
    match window {
        Some(w) => store.kv_set(&window_key(&account.base_url, &used), &w.to_string())?,
        None => store.kv_delete(&window_key(&account.base_url, &used))?,
    }
    Ok(account)
}

/// Load an Ollama model and see how much text it takes at once. Too little, and Heron keeps the same model
/// under a name of its own with more: settings only, without a second copy on the disk.
async fn with_room(preset: &Preset, model: &str) -> Result<(String, Option<u64>)> {
    let about = ask(format!("{}/api/show", root(preset)), Some(json!({"model": model})), QUICK).await.unwrap_or(Value::Null);
    let most = about["model_info"].as_object().and_then(|i| i.iter().find(|(k, _)| k.ends_with(".context_length"))).and_then(|(_, v)| v.as_u64());
    ask(format!("{}/api/generate", root(preset)), Some(json!({"model": model, "stream": false})), LOADING).await.with_context(|| format!("Ollama could not start {model}."))?;
    let running = ask(format!("{}/api/ps", root(preset)), None, QUICK).await.unwrap_or(Value::Null);
    let now = running["models"].as_array().into_iter().flatten().find(|m| name_of(m) == model).and_then(|m| m["context_length"].as_u64());
    let want = most.map_or(WINDOW, |most| most.min(WINDOW));
    // An Ollama too old to say is taken at its usual 4,096.
    if now.is_some_and(|now| now >= want) {
        return Ok((model.to_string(), now));
    }
    let own = format!("{OWN}{model}");
    crate::job_opts::check_model_pin(&own).map_err(|_| anyhow::anyhow!("The name of this model is too long for Heron."))?;
    ask(format!("{}/api/create", root(preset)), Some(json!({"model": own, "from": model, "parameters": {"num_ctx": want}, "stream": false})), LOADING).await.with_context(|| format!("Ollama could not give {model} enough room for Heron."))?;
    Ok((own, Some(want)))
}

async fn loaded_in_lm_studio(preset: &Preset, model: &str) -> Option<u64> {
    let said = ask(format!("{}/api/v0/models", root(preset)), None, QUICK).await.ok()?;
    said["data"].as_array()?.iter().find(|m| name_of(m) == model)?["loaded_context_length"].as_u64()
}

fn window_key(base_url: &str, model: &str) -> String {
    format!("local_window:{}:{model}", accounts::origin(base_url).unwrap_or_default())
}

/// Why a model that answered will still forget what it was told. None when it has room enough.
pub fn short_of_room(store: &Store, account: &Account) -> Option<String> {
    let window = window_of(store, &account.base_url, &account.model)?;
    (window < BESIDE_THE_CONVERSATION).then(|| format!("It works, but it takes only {window} tokens at once, so it will forget what you said. Raise its context length to {WINDOW} in the app it runs in, then press Use again."))
}

fn window_of(store: &Store, base_url: &str, model: &str) -> Option<u64> {
    store.kv_get(&window_key(base_url, model)).and_then(|w| w.parse().ok())
}

/// How many tokens of conversation fit: the owner's setting, or less where the model on this computer takes less.
pub fn conversation_budget(store: &Store, cfg: &Config) -> usize {
    let set = cfg.agent.context_tokens;
    if cfg.llm.provider.trim() != "http" || !crate::llm::endpoint_is_local(&cfg.llm.base_url) {
        return set;
    }
    match window_of(store, &cfg.llm.base_url, &cfg.llm.model) {
        Some(window) => set.min(window.saturating_sub(BESIDE_THE_CONVERSATION).max(2_000) as usize),
        None => set,
    }
}

#[cfg(test)]
#[path = "local_models_tests.rs"]
mod tests;

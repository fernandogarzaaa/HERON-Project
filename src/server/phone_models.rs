//! Which model each bot answers with, for the phone. Only accounts that are already on this computer can be
//! chosen. Adding one, signing in and keys stay here: the phone gets a short name, never an address, a key,
//! or anything about a login.

use super::*;
use crate::accounts::{self, Account};
use crate::config::Config;

/// The maker's name as the owner knows it. A server of the owner's own is not named.
fn maker(provider: &str, base_url: &str) -> String {
    if let Some(spec) = crate::cli_llm::spec_for(provider) {
        return match spec.id {
            "claude-cli" => "Claude",
            "codex-cli" => "ChatGPT",
            "gemini-cli" => "Gemini",
            "grok-cli" => "Grok",
            _ => spec.display_name.split(" (").next().unwrap_or("Another AI"),
        }
        .into();
    }
    if let Some(preset) = accounts::PRESETS.iter().find(|p| p.base_url.trim_end_matches('/') == base_url.trim().trim_end_matches('/')) {
        let name = preset.name.split(" (").next().unwrap_or(preset.name);
        return name.strip_suffix(" models").unwrap_or(name).into();
    }
    match url::Url::parse(base_url.trim()).is_ok_and(|u| accounts::is_loopback(&u)) {
        true => "Your own model".into(),
        false => "Another AI".into(),
    }
}

/// Where the words of a bot on this account go. None: they stay on this computer. A server is not named by its address.
fn company(provider: &str, base_url: &str) -> Option<String> {
    let name = accounts::company(provider, base_url)?;
    let is_host = url::Url::parse(base_url.trim()).is_ok_and(|u| u.host_str() == Some(name.as_str()));
    Some(if is_host { "a service you set up".into() } else { name })
}

/// A model's name as the phone sees it. A server at home often names a model by its file, and the folders say who owns it.
fn shown(model: &str) -> &str {
    let is_path = model.starts_with(['/', '~', '\\']) || model.starts_with("file:") || model.as_bytes().get(1..3).is_some_and(|b| b == b":\\" || b == b":/");
    if !is_path {
        return model;
    }
    model.rsplit(['/', '\\']).find(|part| !part.is_empty()).unwrap_or("model")
}

fn all_shown(models: &[String]) -> Vec<&str> {
    let mut seen = std::collections::HashSet::new();
    models.iter().map(|m| shown(m)).filter(|m| seen.insert(*m)).collect()
}

/// The model the phone means, when exactly one has that name.
fn meant<'a>(name: &str, models: &'a [String]) -> Option<&'a str> {
    let mut found = models.iter().filter(|m| shown(m) == name);
    found.next().filter(|_| found.next().is_none()).map(String::as_str)
}

/// The owner's own name for an account, when it can't be a login or a key.
fn plain(name: &str) -> Option<&str> {
    let name = name.trim();
    let secret = name.contains(['@', '/', '\\']) || crate::util::redact_secrets(name) != name || name.split_whitespace().any(|w| w.chars().count() > 20);
    (!secret && !name.is_empty()).then_some(name)
}

/// A name for each account. The owner's own is used only where the maker's doesn't tell two apart.
fn names(all: &[Account]) -> Vec<String> {
    let makers: Vec<String> = all.iter().map(|a| maker(&a.provider, &a.base_url)).collect();
    let mut taken: Vec<String> = vec![];
    for (a, made) in all.iter().zip(&makers) {
        let shared = makers.iter().filter(|m| *m == made).count() > 1;
        let first = match plain(&a.name) {
            Some(own) if shared && own.eq_ignore_ascii_case(made) => made.clone(),
            Some(own) if shared => format!("{made}, {own}"),
            _ => made.clone(),
        };
        let name = std::iter::once(first.clone()).chain((2..).map(|n| format!("{first} {n}"))).find(|n| !taken.contains(n)).unwrap_or(first);
        taken.push(name);
    }
    taken
}

/// The model names known without asking anyone: the account's own, those Heron offers for a subscription,
/// and those its bots already use.
fn known(provider: &str, own: &str, used: impl Iterator<Item = String>) -> Vec<String> {
    let mut all: Vec<String> = std::iter::once(own.to_string()).chain(accounts::suggested_models(provider).iter().map(|m| m.to_string())).chain(used).filter(|m| !m.trim().is_empty()).collect();
    let mut seen = std::collections::HashSet::new();
    all.retain(|m| seen.insert(m.clone()));
    all
}

/// The model in Settings, which Heron itself always answers with.
fn settled(cfg: &Config) -> &str {
    if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) { &cfg.llm.cli_model } else { &cfg.llm.model }
}

fn used(bots: &[crate::agents::NamedAgent], account: &str) -> impl Iterator<Item = String> {
    bots.iter().filter(|b| b.account.as_deref().unwrap_or_default() == account).filter_map(|b| b.model.clone()).collect::<Vec<_>>().into_iter()
}

fn pick(bot: &crate::agents::NamedAgent) -> Value {
    json!({"account": bot.account.as_deref().unwrap_or_default(), "model": shown(bot.model.as_deref().unwrap_or_default())})
}

/// What there is to choose from, and what each bot has now. The empty account is the model in Settings.
pub(super) async fn list(State(st): S) -> ApiResult {
    let (cfg, store) = (st.app.cfg(), &st.app.store);
    let (all, bots) = (accounts::list(store)?, crate::agents::list(store)?);
    let mut choices = vec![json!({"id": "", "name": maker(&cfg.llm.provider, &cfg.llm.base_url), "company": company(&cfg.llm.provider, &cfg.llm.base_url), "model": shown(settled(&cfg)), "models": all_shown(&known(&cfg.llm.provider, settled(&cfg), used(&bots, ""))), "more": false, "ready": true})];
    for (a, name) in all.iter().zip(names(&all)) {
        choices.push(json!({"id": a.id, "name": name, "company": company(&a.provider, &a.base_url), "model": shown(&a.model), "models": all_shown(&known(&a.provider, &a.model, used(&bots, &a.id))), "more": !a.is_cli(), "ready": accounts::blocker(a).is_none()}));
    }
    let picks: serde_json::Map<String, Value> = bots.iter().map(|b| (b.id.clone(), pick(b))).collect();
    Ok(Json(json!({"choices": choices, "bots": picks})))
}

fn account(st: &ServerState, id: &str) -> std::result::Result<Account, ApiError> {
    let account = accounts::get(&st.app.store, id).map_err(|_| ApiError(StatusCode::NOT_FOUND, "That account is no longer on your computer.".into()))?;
    match accounts::blocker(&account) {
        None => Ok(account),
        Some(_) => Err(ApiError(StatusCode::CONFLICT, "That account isn't ready. Finish setting it up on your computer.".into())),
    }
}

/// Ask an account's provider for its models. What went wrong can name the account or its server, so it stays here.
async fn offered(st: &ServerState, account: &Account) -> std::result::Result<Vec<String>, ApiError> {
    accounts::models(&st.app.cfg(), account).await.map_err(|e| {
        eprintln!("heron: an account's models could not be listed for the phone: {}", crate::util::redact_secrets(&format!("{e:#}")));
        ApiError(StatusCode::BAD_GATEWAY, "Your computer couldn't get the list of models. Check the account there.".into())
    })
}

/// Every model one account offers. Only an account with a key can be asked.
pub(super) async fn models(State(st): S, Path(id): Path<String>) -> ApiResult {
    let account = account(&st, &id)?;
    Ok(Json(json!({"models": all_shown(&offered(&st, &account).await?)})))
}

/// Let a bot answer with another account or model that is already here. It changes nothing about what the bot may do.
pub(super) async fn switch(State(st): S, Path(id): Path<String>, axum::Extension(phone): axum::Extension<crate::phones::Phone>, Json(b): Json<Value>) -> ApiResult {
    let (Some(chosen), Some(model)) = (b.get("account").and_then(Value::as_str), b.get("model").and_then(Value::as_str)) else { return Err(bad("Say which account and which model.")) };
    let store = &st.app.store;
    if id == "heron" {
        return Err(ApiError(StatusCode::CONFLICT, "Heron answers with the model in Settings on your computer.".into()));
    }
    let bots = crate::agents::list(store)?;
    if !bots.iter().any(|b| b.id == id) {
        return Err(ApiError(StatusCode::NOT_FOUND, "That bot is no longer on your computer.".into()));
    }
    let account = if chosen.is_empty() { None } else { Some(account(&st, chosen)?) };
    let mut full = String::new();
    if !model.is_empty() {
        let cfg = st.app.cfg();
        let (provider, own) = account.as_ref().map_or((cfg.llm.provider.as_str(), settled(&cfg)), |a| (a.provider.as_str(), a.model.as_str()));
        let mut there = known(provider, own, used(&bots, chosen));
        if let (None, Some(a)) = (meant(model, &there), account.as_ref().filter(|a| !a.is_cli())) {
            there = offered(&st, a).await?;
        }
        full = meant(model, &there).ok_or_else(|| bad("That model is not one this account offers, or two there have that name."))?.to_string();
    }
    // The account first: changing it clears the old one's model.
    crate::agents::set_account(store, &id, chosen)?;
    let bot = crate::agents::set_model(store, &id, &full).map_err(|_| bad("That model could not be saved."))?;
    store.audit("", "agent.model", &format!("{} {}", bot.name, if model.is_empty() { "default" } else { model }), "phone", &phone.name);
    Ok(Json(pick(&bot)))
}

#[cfg(test)]
mod tests {
    use super::super::phones::tests::{mac, Mac};
    use super::*;

    fn save(mac: &Mac, name: &str, provider: &str, base_url: &str, model: &str, key: Option<&str>) -> Account {
        let draft = accounts::Draft { name: name.into(), provider: provider.into(), model: model.into(), base_url: base_url.into(), key: key.map(str::to_string), ..Default::default() };
        accounts::create(&mac.st.app.cfg(), &mac.st.app.store, &draft).unwrap()
    }

    #[tokio::test]
    async fn the_phone_sees_names_and_never_a_key_an_address_or_a_login() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        save(&mac, "ann@example.com", "claude-cli", "", "", None);
        save(&mac, "Work", "claude-cli", "", "claude-opus-5-6", None);
        save(&mac, "Mine", "http", "https://api.openai.com/v1", "gpt-6-luna", Some("sk-very-secret"));
        save(&mac, "Lab", "http", "https://llm.private-lab.example/v1", "lab-1", Some("sk-other-secret"));
        let said = phone.json("GET", "/team/models", Value::Null).await;
        let names: Vec<&str> = said["choices"].as_array().unwrap()[1..].iter().map(|c| c["name"].as_str().unwrap()).collect();
        assert_eq!(names, ["Claude", "Claude, Work", "ChatGPT", "Another AI"]);
        for choice in said["choices"].as_array().unwrap() {
            let mut keys: Vec<&str> = choice.as_object().unwrap().keys().map(String::as_str).collect();
            keys.sort();
            assert_eq!(keys, ["company", "id", "model", "models", "more", "name", "ready"], "nothing else is sent");
        }
        let text = said.to_string();
        for private in ["example", "secret", "sk-", "https", "has_key", "login", "Mine", "Lab"] {
            assert!(!text.contains(private), "{private} in {text}");
        }
    }

    #[tokio::test]
    async fn a_bot_moves_only_to_a_model_that_is_already_here() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        crate::agents::create(store, "Penny", "Be brief.", "ask", vec!["Penny".into()]).unwrap();
        let before = crate::agents::list(store).unwrap().remove(0);
        let claude = save(&mac, "Claude", "claude-cli", "", "", None);
        let empty = save(&mac, "ChatGPT", "http", "https://api.openai.com/v1", "gpt-6-luna", None);
        let went = |account: &str, model: &str| json!({"account": account, "model": model});

        let now = phone.json("POST", "/team/bots/penny/model", went(&claude.id, "claude-sonnet-5-6")).await;
        assert_eq!(now, went(&claude.id, "claude-sonnet-5-6"));
        assert_eq!(phone.json("GET", "/team/models", Value::Null).await["bots"]["penny"], now);
        let saved = crate::agents::list(store).unwrap().remove(0);
        assert_eq!(crate::agents::NamedAgent { account: None, model: None, ..saved.clone() }, before, "nothing else about the bot changes");

        for (path, body, status) in [
            ("/team/bots/penny/model", went("nope", ""), 404),
            ("/team/bots/penny/model", went(&empty.id, "gpt-6-luna"), 409),
            ("/team/bots/penny/model", went(&claude.id, "--yolo"), 400),
            ("/team/bots/penny/model", went(&claude.id, "made-up"), 400),
            ("/team/bots/penny/model", json!({"account": claude.id}), 400),
            ("/team/bots/heron/model", went(&claude.id, ""), 409),
            ("/team/bots/nobody/model", went(&claude.id, ""), 404),
        ] {
            assert_eq!(phone.send("POST", path, body.clone()).await.status(), status, "{path} {body}");
        }
        assert_eq!(phone.send("GET", &format!("/team/models/{}", empty.id), Value::Null).await.status(), 409, "an account without a key asks nobody");
        assert_eq!(crate::agents::list(store).unwrap(), [saved], "a refused change leaves the bot as it was");

        let back = phone.json("POST", "/team/bots/penny/model", went("", "")).await;
        assert_eq!(back, went("", ""));
        assert_eq!(crate::agents::list(store).unwrap(), [before]);
        assert_eq!(accounts::list(store).unwrap(), [claude, empty], "the accounts are untouched");
    }

    #[tokio::test]
    async fn a_model_named_by_its_file_is_shown_without_its_folders() {
        for (full, short) in [("/Users/ann/models/small.gguf", "small.gguf"), ("~/m/small.gguf/", "small.gguf"), (r"C:\Users\ann\small.gguf", "small.gguf"), ("file:///Users/ann/small", "small"), ("openai/gpt-6-luna", "openai/gpt-6-luna"), ("small:7b", "small:7b"), ("", "")] {
            assert_eq!(shown(full), short);
        }
        let two = ["/a/small".to_string(), "/b/small".to_string()];
        assert_eq!((meant("small", &two[..1]), meant("small", &two), meant("/a/small", &two)), (Some("/a/small"), None, None));

        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let store = &mac.st.app.store;
        crate::agents::create(store, "Penny", "", "ask", vec!["Penny".into()]).unwrap();
        let own = save(&mac, "Home", "http", "http://127.0.0.1:9/v1", "/Users/ann/models/small.gguf", None);
        phone.json("POST", "/team/bots/penny/model", json!({"account": own.id, "model": "small.gguf"})).await;
        assert_eq!(crate::agents::list(store).unwrap()[0].model.as_deref(), Some("/Users/ann/models/small.gguf"));
        let said = phone.json("GET", "/team/models", Value::Null).await;
        assert_eq!((said["bots"]["penny"]["model"].as_str(), &said["choices"][1]["models"], &said["choices"][1]["company"]), (Some("small.gguf"), &json!(["small.gguf"]), &Value::Null));
        assert!(!said.to_string().contains("ann"));
    }

    #[test]
    fn the_phone_is_told_who_reads_a_bots_words() {
        let to = |provider: &str, url: &str| company(provider, url);
        assert_eq!(to("claude-cli", "").as_deref(), Some("Anthropic"));
        assert_eq!(to("http", "https://api.openai.com/v1").as_deref(), Some("OpenAI"));
        assert_eq!(to("http", "https://llm.private-lab.example/v1").as_deref(), Some("a service you set up"));
        assert_eq!(to("http", "http://localhost:11434/v1"), None);
    }

    /// The account's server is asked by this computer. What it says when it fails can name the server, so the phone isn't told.
    #[tokio::test]
    async fn a_failed_look_for_models_tells_the_phone_nothing_private() {
        let mac = mac(vec![], |_| {}).await;
        let phone = mac.pair().await;
        let own = save(&mac, "Attic server", "http", "http://127.0.0.1:9/v1", "small", None);
        let r = phone.send("GET", &format!("/team/models/{}", own.id), Value::Null).await;
        assert_eq!(r.status(), 502);
        let said = r.text().await.unwrap();
        assert!(!said.contains("Attic") && !said.contains("127.0.0.1"), "{said}");
    }
}

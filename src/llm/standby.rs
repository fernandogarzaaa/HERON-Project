//! Which connected model answers when the chosen one cannot.
//!
//! A key expires, credit runs out, a provider is down: the owner wants the answer, not the error. When
//! a model call fails for a reason that belongs to the account and not to the request, the same call
//! goes to the owner's other model accounts, one after another, until one answers. The conversation
//! keeps its own account and goes back to it as soon as that works again.
//!
//! What never changes with a switch:
//! - Only accounts the owner connected take part, each with its own key at its own address. A key Heron
//!   merely found in the environment is never switched to (`route::settings_ready`).
//! - A model on this computer or the owner's network is not replaced by a company's: what stays at home
//!   was meant to.
//! - A spending limit that stops the chosen model stops the turn, and every other account's calls pass
//!   the same limits.
//! - Work nobody attends uses a subscription login only when the owner allowed that.
//! - Once part of a reply was shown, no other model starts it again.
//!
//! The switch is not announced. The activity log and Settings say who answered and why.

use super::explain::{self, Problem};
use super::{ChatRequest, ChatResponse, DeltaFn, Llm, Message};
use crate::accounts::{self, SETTINGS};
use crate::config::{Config, OnLimit};
use crate::inherit::route;
use crate::senses::{give, Share};
use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::future::Future;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

/// How long an account the owner has to repair is left alone before it is tried first again.
const REPAIR_SECS: i64 = 15 * 60;
/// The same for trouble that passes by itself.
const PASSING_SECS: i64 = 60;

/// What may be done for the work under way.
#[derive(Debug, Clone, Copy, Default)]
pub struct Rule {
    /// Someone asked for this and is waiting for it.
    pub attended: bool,
    /// The caller has its own way to go on at a usage limit, as a team does.
    pub own_limits: bool,
}

/// Another account than the chosen one is answering.
#[derive(Debug, Clone, PartialEq)]
pub struct Acting {
    pub account: String,
    pub model: String,
    /// For the owner: why, and who answers instead.
    pub why: String,
    identity: (String, String),
}

#[derive(Clone)]
pub(super) enum Answer {
    Provider((String, String)),
    Fallback((String, String)),
    Account(Acting),
}

struct Run {
    rule: Rule,
    shared: Mutex<Shared>,
}

/// What the owner shared with the turn's message, and the pictures from a moment before.
#[derive(Default)]
struct Shared {
    now: Vec<Share>,
    earlier: Vec<Share>,
}

tokio::task_local! {
    static RUN: Run;
    /// Set while an account is being tried, so that it does not look for a stand-in itself.
    static TRYING: ();
    /// Set while a second opinion or other chosen-only call must not change provider.
    static CHOSEN_ONLY: ();
    /// Set while another account could take over: long waits for this one are then pointless.
    static QUICK: ();
}

/// Do `work` under `rule`. Boxed at once and no `async fn`: a turn is a large future, and every layer
/// that holds it by value would take its size on the stack again.
pub fn run<F: Future>(rule: Rule, work: F) -> impl Future<Output = F::Output> {
    RUN.scope(Run { rule, shared: Mutex::default() }, Box::pin(super::answering(work)))
}

/// Do a turn's work under the rule around it, or as unattended work when there is none.
pub fn turn<F: Future>(work: F) -> impl Future<Output = F::Output> {
    run(rule(), work)
}

/// Do `work` with no account standing in for another: a second opinion is shown under the name of the AI
/// that gave it, and goes to nobody the owner did not pick.
pub fn as_chosen<F: Future>(work: F) -> impl Future<Output = F::Output> {
    CHOSEN_ONLY.scope((), TRYING.scope((), work))
}

/// True while a call must stay on the model the owner picked.
pub(crate) fn stays_on_chosen() -> bool {
    CHOSEN_ONLY.try_with(|_| ()).is_ok()
}

pub(crate) fn answered_elsewhere() -> bool {
    matches!(super::answered(), Some(Answer::Account(_) | Answer::Fallback(_)))
}

fn rule() -> Rule {
    RUN.try_with(|r| r.rule).unwrap_or_default()
}

pub(crate) fn permits_subscription(cfg: &Config) -> bool {
    rule().attended || !accounts::subscription_held(cfg)
}

fn switches_at_limits(settings: &Config) -> bool {
    !rule().own_limits && settings.inherit.on_limit != OnLimit::Ask
}

pub(crate) fn permits_backup(settings: &Config, failure: Option<&anyhow::Error>) -> bool {
    settings.llm.switch_accounts
        && (switches_at_limits(settings)
            || failure.is_some_and(|error| accounts::limit_from_error(&format!("{error:#}"), chrono::Local::now()).is_none()))
}

/// The account that answered this turn's last call, when it was not the chosen one.
pub fn acting() -> Option<Acting> {
    match super::answered()? {
        Answer::Account(account) => Some(account),
        Answer::Provider(_) | Answer::Fallback(_) => None,
    }
}

/// Do `work` as if `account` were answering in place of the chosen one.
#[cfg(test)]
pub fn standing_in<T>(account: &str, model: &str, work: impl FnOnce() -> T) -> T {
    let acting = Acting { account: account.into(), model: model.into(), why: String::new(), identity: Default::default() };
    super::ANSWERED.sync_scope(Some(Answer::Account(acting)).into(), work)
}

/// The answering account's `(provider, cli_version)`, for the activity log.
pub(super) fn identity() -> Option<(String, String)> {
    Some(match super::answered()? {
        Answer::Account(account) => account.identity,
        Answer::Provider(identity) | Answer::Fallback(identity) => identity,
    })
}

/// Keep what was shared with this turn's message: a stand-in may see or hear what the chosen model can't.
pub fn shared(now: &[Share], earlier: &[Share]) {
    let _ = RUN.try_with(|r| *r.shared.lock().unwrap_or_else(|e| e.into_inner()) = Shared { now: now.to_vec(), earlier: earlier.to_vec() });
}

/// Everything the owner shared with this turn, for an agent that is handed part of it.
pub fn handed_on() -> Vec<Share> {
    RUN.try_with(|r| {
        let shared = r.shared.lock().unwrap_or_else(|e| e.into_inner());
        [shared.earlier.clone(), shared.now.clone()].concat()
    })
    .unwrap_or_default()
}

/// `req`, written for the model in `from`, with the shared things in the form the one in `to` takes.
fn fitted(req: &ChatRequest, from: &Config, to: &Config) -> ChatRequest {
    // The model that was asked for is a name on the chosen account.
    let mut req = ChatRequest { model: None, ..req.clone() };
    let _ = RUN.try_with(|r| {
        let shared = r.shared.lock().unwrap_or_else(|e| e.into_inner());
        let (old, new) = (give(from, &shared.now), give(to, &shared.now));
        let (old_earlier, new_earlier) = (give(from, &shared.earlier).media, give(to, &shared.earlier).media);
        // The message is the one that carries them. Without words of its own it is found by its pictures.
        let mine = |m: &&mut Message| {
            let media = old_earlier.len() + old.media.len();
            m.role == "user" && m.text().contains(&old.text) && (!old.text.is_empty() || (media > 0 && m.images.starts_with(&old_earlier)))
        };
        let Some(message) = req.messages.iter_mut().rev().find(mine) else { return };
        if !old.text.is_empty() {
            message.content = Some(message.text().replacen(&old.text, &new.text, 1));
        }
        // They were dropped when a provider refused them: then they stay out.
        if !message.images.is_empty() || old_earlier.is_empty() && old.media.is_empty() {
            message.images = [new_earlier, new.media].concat();
        }
    });
    req
}

/// How often a failed call is repeated on the same account, of the `most` that are allowed.
pub(super) fn retries(most: u32) -> u32 {
    if QUICK.try_with(|_| ()).is_ok() { most.min(1) } else { most }
}

/// The wait before a repeat, of the one that was worked out.
pub(super) fn wait(planned: std::time::Duration) -> std::time::Duration {
    if QUICK.try_with(|_| ()).is_ok() { planned.min(std::time::Duration::from_secs(1)) } else { planned }
}

/// Why an account cannot answer now. `why` follows the account's name in a sentence.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Trouble {
    why: String,
    until: i64,
    /// The provider, address and model it was seen on.
    on: String,
    #[serde(skip)]
    limit: bool,
}

fn fingerprint(cfg: &Config) -> String {
    [&cfg.llm.provider, &cfg.llm.base_url, &cfg.llm.model, &cfg.llm.cli_model, &cfg.llm.cli_config_dir].map(|s| s.trim()).join(" ")
}

/// What a failed call says about the account. None: the request itself is at fault, or the owner's own
/// limit stopped it, and another account would not help or must not be asked.
fn trouble(e: &anyhow::Error, cfg: &Config) -> Option<Trouble> {
    let text = format!("{e:#}");
    if e.is::<crate::model_policy::Blocked>() || crate::spending::is_stop(e) || e.downcast_ref::<crate::risk_notice::RiskNoticeNotAccepted>().is_some() || crate::link::look::is_vision_rejection(&text) {
        return None;
    }
    let now = crate::util::now_ts();
    let seen = |why: &str, secs: i64| Some(Trouble { why: why.into(), until: now + secs, on: fingerprint(cfg), limit: false });
    if e.downcast_ref::<crate::cli_llm::CliLoggedOut>().is_some() {
        return seen("is signed out", REPAIR_SECS);
    }
    if e.downcast_ref::<crate::cli_llm::CliVersionUntested>().is_some() {
        return seen("was updated to a version Heron has not checked", REPAIR_SECS);
    }
    let problem = explain::problem(&text);
    match problem {
        Some(Problem::TooLong) => return None,
        Some(Problem::Credit) => return seen("is out of credit", REPAIR_SECS),
        _ => {}
    }
    if let Some(until) = accounts::limit_from_error(&text, chrono::Local::now()) {
        return Some(Trouble { why: "is at its limit for now".into(), until, on: fingerprint(cfg), limit: true });
    }
    match problem {
        Some(Problem::Key) => seen("did not accept its key", REPAIR_SECS),
        Some(Problem::NoSuchModel) => seen("does not know the chosen model", REPAIR_SECS),
        Some(Problem::Unreachable) => seen(UNREACHABLE, PASSING_SECS),
        Some(Problem::Busy | Problem::Down | Problem::Slow | Problem::CutOff | Problem::Empty) => seen("is having problems", PASSING_SECS),
        // `explain::no_key`, said before anything is sent.
        _ if text.starts_with("No model is connected yet") => seen("has no key", REPAIR_SECS),
        // A CLI's own words tell little apart, but the prompt it was given is never the reason.
        _ if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) => seen("could not answer", PASSING_SECS),
        _ => None,
    }
}

const UNREACHABLE: &str = "could not be reached";

pub(crate) fn key(id: &str) -> String {
    format!("account_trouble:{id}")
}

fn note(store: &Store, id: &str, t: &Trouble) {
    let _ = if t.limit { accounts::note_limited(store, id, t.until) } else { serde_json::to_string(t).map_err(Into::into).and_then(|raw| store.kv_set(&key(id), &raw)) };
}

fn known(store: &Store, id: &str, cfg: &Config) -> Option<Trouble> {
    let saved = store.kv_get(&key(id)).and_then(|raw| serde_json::from_str::<Trouble>(&raw).ok()).filter(|t| t.until > crate::util::now_ts() && t.on == fingerprint(cfg));
    saved.or_else(|| accounts::limited_until(store, id).map(|until| Trouble { why: "is at its limit for now".into(), until, on: String::new(), limit: true }))
}

/// For Settings: what is wrong with an account now, when it is not a usage limit. `cfg` is what a call
/// on the account runs under.
pub fn trouble_now(store: &Store, id: &str, cfg: &Config) -> Option<String> {
    known(store, id, cfg).filter(|t| !t.limit).map(|t| t.why)
}

/// The account a call was meant for.
pub(super) struct Chosen<'a> {
    pub id: &'a str,
    /// What the call runs under.
    pub cfg: &'a Config,
    /// The owner's own settings.
    pub settings: &'a Config,
    /// The client of the model in Settings, when that is not the chosen one.
    pub main: Option<&'a dyn Llm>,
    pub store: &'a Store,
}

fn name(store: &Store, id: &str, cfg: &Config) -> String {
    if id != SETTINGS {
        return route::name(store, id);
    }
    accounts::company(&cfg.llm.provider, &cfg.llm.base_url).unwrap_or_else(|| "Your own model".into())
}

/// The accounts that may take over from `id`, the best first.
fn others(settings: &Config, store: &Store, id: &str, cfg: &Config, attended: bool) -> Vec<(String, Config)> {
    if !settings.llm.switch_accounts || super::is_demo(cfg) {
        return vec![];
    }
    let here = local(cfg);
    let mut all = route::others(settings, store, cfg, attended).unwrap_or_default();
    all.retain(|(other, c)| other != id && (!here || local(c)));
    // A model of one's own is usually the weaker one.
    all.sort_by_key(|(_, c)| local(c));
    all
}

/// Is the model the owner's own: on this computer, or on another one of their network? This asks where
/// the words go. Whether a key is needed is `endpoint_is_local`'s question, which is narrower.
fn local(cfg: &Config) -> bool {
    local_endpoint(&cfg.llm.provider, &cfg.llm.base_url)
}

pub(crate) fn local_endpoint(provider: &str, base_url: &str) -> bool {
    !crate::cli_llm::is_cli_provider(provider.trim()) && at_home(base_url)
}

fn at_home(base_url: &str) -> bool {
    let address = base_url.trim();
    if address.is_empty() {
        return false;
    }
    let parse = |a: &str| url::Url::parse(a).ok().filter(url::Url::has_host);
    // An address nobody can read is not taken for a company's.
    let Some(url) = parse(address).or_else(|| parse(&format!("http://{address}"))) else { return true };
    match url.host() {
        Some(url::Host::Ipv4(ip)) => crate::permissions::is_private_ip(&ip.into()),
        Some(url::Host::Ipv6(ip)) => crate::permissions::is_private_ip(&ip.into()),
        Some(url::Host::Domain(name)) => {
            let name = name.trim_end_matches('.').to_ascii_lowercase();
            !name.contains('.') || [".local", ".localhost", ".lan", ".internal", ".home.arpa", ".ts.net"].iter().any(|end| name.ends_with(end))
        }
        None => true,
    }
}

/// Could another account do unattended work the model in Settings cannot?
pub fn covers_unattended(settings: &Config, store: &Store) -> bool {
    others(settings, store, SETTINGS, settings, false).iter().any(|(id, cfg)| known(store, id, cfg).is_none())
}

/// Could another account answer for the one with this id, whatever is wrong with that one?
pub fn covers(settings: &Config, store: &Store, id: &str, cfg: &Config) -> bool {
    others(settings, store, id, cfg, rule().attended).iter().any(|(other, c)| other != SETTINGS || route::settings_ready(c))
}

/// No connected account could answer. Its text is what the owner reads.
#[derive(Debug)]
pub struct NoneWorks(String);

impl std::fmt::Display for NoneWorks {
    fn fmt(&self, f: &mut std::fmt::Formatter) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for NoneWorks {}

fn none_works(failed: &[(String, String)]) -> NoneWorks {
    if failed.iter().all(|(_, why)| why == UNREACHABLE) {
        return NoneWorks("Heron can't reach any of your AI accounts, so check the internet connection of the computer it runs on.".into());
    }
    let mut parts: Vec<String> = vec![];
    for (name, why) in failed {
        let part = format!("{name} {why}");
        if !parts.contains(&part) {
            parts.push(part);
        }
    }
    let last = parts.pop().unwrap_or_default();
    let list = if parts.is_empty() { last } else { format!("{} and {last}", parts.join(", ")) };
    NoneWorks(format!("None of your AI accounts can answer right now: {list}. Check their keys and sign-ins in Heron on your computer, in Settings under Model and on the Agents page."))
}

/// One call, answered by the chosen account or by the next one that works.
pub(super) async fn chat(home: &dyn Llm, chosen: Chosen<'_>, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
    super::note_answered(None);
    if TRYING.try_with(|_| ()).is_ok() {
        return home.chat(req, on_delta).await;
    }
    let (store, rule) = (chosen.store, rule());
    let others = others(chosen.settings, store, chosen.id, chosen.cfg, rule.attended);
    if others.is_empty() {
        return TRYING.scope((), home.chat(req, on_delta)).await;
    }
    // At a usage limit, someone else may decide: the owner, when asked for, or the team.
    let limits_too = switches_at_limits(chosen.settings);
    let out = known(store, chosen.id, chosen.cfg).filter(|t| limits_too || !t.limit);

    // The chosen one, unless it is known not to work; the others; and last those with known trouble,
    // which may be over by now. None is the chosen one.
    let (ready, doubtful): (Vec<_>, Vec<_>) = others.into_iter().partition(|(id, c)| known(store, id, c).is_none());
    let mut queue: Vec<Option<(String, Config)>> = ready.into_iter().map(Some).collect();
    queue.insert(if out.is_some() { queue.len() } else { 0 }, None);
    queue.extend(doubtful.into_iter().map(Some));

    let shown = AtomicBool::new(false);
    let forward = |text: &str| {
        shown.store(true, Ordering::Relaxed);
        on_delta(text);
    };
    let home_name = name(store, chosen.id, chosen.cfg);
    let mut home_why = out.map(|t| t.why);
    let mut failed: Vec<(String, String)> = vec![];
    let mut no_pictures = None;
    for next in queue {
        let Some((id, cfg)) = next else {
            match TRYING.scope((), QUICK.scope((), home.chat(req.clone(), &forward))).await {
                Ok(resp) => return Ok(resp),
                Err(e) => {
                    let Some(t) = trouble(&e, chosen.cfg).filter(|t| !shown.load(Ordering::Relaxed) && (limits_too || !t.limit)) else { return Err(e) };
                    note(store, chosen.id, &t);
                    home_why = Some(t.why.clone());
                    failed.insert(0, (home_name.clone(), t.why));
                }
            }
            continue;
        };
        let other = name(store, &id, &cfg);
        // Only looked at now: it may open the keychain.
        if id == SETTINGS && !route::settings_ready(&cfg) {
            continue;
        }
        let own;
        let client: &dyn Llm = match chosen.main.filter(|_| id == SETTINGS) {
            Some(main) => main,
            None => match accounts::client(&cfg, store) {
                Ok(client) => {
                    own = client;
                    own.as_ref()
                }
                Err(_) => {
                    failed.push((other, "could not start".into()));
                    continue;
                }
            },
        };
        if crate::model_policy::check_client(client).is_err() {
            failed.push((other, "does not fit the privacy setting of this conversation".into()));
            continue;
        }
        let same = fitted(&req, chosen.cfg, &cfg);
        match TRYING.scope((), QUICK.scope((), client.chat(same, &forward))).await {
            Ok(resp) if matches!(super::answered(), Some(Answer::Fallback(_))) => return Ok(resp),
            Ok(resp) => {
                let why = format!("{home_name} {}, so {other} answers", home_why.as_deref().unwrap_or("could not answer"));
                let account = Acting { account: id, model: resp.model.clone(), why, identity: client.audit_identity() };
                super::note_answered(Some(Answer::Account(account)));
                return Ok(resp);
            }
            Err(e) if shown.load(Ordering::Relaxed) => return Err(e),
            Err(e) => {
                let found = trouble(&e, &cfg);
                if let Some(t) = &found {
                    note(store, &id, t);
                }
                let why = if crate::spending::is_stop(&e) { "is held by your spending limit".into() } else { found.map_or_else(|| "could not answer".into(), |t| t.why) };
                failed.push((other, why));
                if crate::link::look::is_vision_rejection(&format!("{e:#}")) {
                    no_pictures = Some(e);
                }
            }
        }
    }
    // The caller asks again without the picture, and an account that can't see one may do that.
    Err(no_pictures.unwrap_or_else(|| none_works(&failed).into()))
}

/// The client of a bot's own account, or of a harness, with the owner's other accounts behind it.
pub struct OnAccount {
    pub own: Arc<dyn Llm>,
    pub cfg: Arc<Config>,
    pub settings: Arc<Config>,
    pub main: Arc<dyn Llm>,
    pub store: Store,
}

#[async_trait::async_trait]
impl Llm for OnAccount {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        let chosen = Chosen { id: crate::harness::account_of(&self.cfg), cfg: &self.cfg, settings: &self.settings, main: Some(self.main.as_ref()), store: &self.store };
        chat(self.own.as_ref(), chosen, req, on_delta).await
    }
    async fn embed(&self, texts: &[String]) -> Result<Vec<Vec<f32>>> {
        self.own.embed(texts).await
    }
    fn requested_provider(&self) -> String {
        self.own.requested_provider()
    }
    fn audit_identity(&self) -> (String, String) {
        identity().unwrap_or_else(|| self.own.audit_identity())
    }
    fn billed_model(&self) -> Option<&str> {
        self.own.billed_model()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::accounts::{test_clients, Draft};
    use crate::llm::{ImagePart, ScriptedLlm, SwappableLlm};
    use std::sync::RwLock;

    /// Fails with these words, after saying `says`.
    struct Fails {
        with: &'static str,
        says: &'static str,
        asked: Mutex<u32>,
    }

    impl Fails {
        fn new(with: &'static str) -> Arc<Fails> {
            Arc::new(Fails { with, says: "", asked: Mutex::new(0) })
        }
        fn asked(&self) -> u32 {
            *self.asked.lock().unwrap()
        }
    }

    #[async_trait::async_trait]
    impl Llm for Fails {
        async fn chat(&self, _: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            *self.asked.lock().unwrap() += 1;
            if !self.says.is_empty() {
                on_delta(self.says);
            }
            anyhow::bail!("{}", self.with)
        }
    }

    const EXPIRED: &str = "[m] 401 Unauthorized from https://openrouter.ai/api/v1: {\"error\":{\"message\":\"API key expired.\"}}\nCheck your API key (see `heron doctor`).";
    const DOWN: &str = "all models failed; last error: [m] 503 Service Unavailable from https://api.openai.com/v1: no";
    const OFFLINE: &str = "all models failed; last error: [m] network error: error sending request for url (https://api.openai.com/v1)";
    const USED_UP: &str = "all models failed; last error: [m] 429 Too Many Requests from https://api.openai.com/v1: You have hit your usage limit. Try again in 3 hours.";

    struct Set {
        _dir: tempfile::TempDir,
        live: super::super::LiveSettings,
        store: Store,
        main: SwappableLlm,
    }

    /// The model in Settings is OpenRouter's, answered by `main`.
    fn set(main: Arc<dyn Llm>, change: impl FnOnce(&mut Config)) -> Set {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        cfg.enroll_test_vault();
        change(&mut cfg);
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let live = Arc::new(RwLock::new(Arc::new(cfg)));
        let llm = SwappableLlm::new(main);
        llm.meter(store.clone());
        llm.stand_by(live.clone());
        Set { _dir: dir, live, store, main: llm }
    }

    impl Set {
        fn cfg(&self) -> Arc<Config> {
            self.live.read().unwrap().clone()
        }
        fn add(&self, name: &str, url: &str, llm: Arc<dyn Llm>) -> String {
            let draft = Draft { name: name.into(), provider: "http".into(), model: format!("{name}-model"), base_url: url.into(), key: Some("k".into()), ..Default::default() };
            let id = accounts::create(&self.cfg(), &self.store, &draft).unwrap().id;
            test_clients::set(&id, llm);
            id
        }
        /// One call: the answer, and who stood in.
        async fn ask(&self, rule: Rule) -> (Result<String>, Option<Acting>) {
            let request = ChatRequest { messages: vec![Message::user("hi")], model: Some("fast".into()), ..Default::default() };
            run(rule, async { (self.main.chat(request, &|_| {}).await.map(|r| r.message.text().to_string()), acting()) }).await
        }
    }

    fn says(text: &str) -> Arc<ScriptedLlm> {
        Arc::new(ScriptedLlm::new(vec![Message::assistant(text), Message::assistant(text), Message::assistant(text)]))
    }

    const OPENAI: &str = "https://api.openai.com/v1";
    const GEMINI: &str = "https://generativelanguage.googleapis.com/v1beta/openai";
    const HERE: Rule = Rule { attended: true, own_limits: false };

    #[tokio::test]
    async fn a_standby_account_replaces_a_previous_answer_until_a_successful_pin() {
        struct Backup(Arc<ScriptedLlm>);

        #[async_trait::async_trait]
        impl Llm for Backup {
            async fn chat(&self, req: ChatRequest, delta: DeltaFn<'_>) -> Result<ChatResponse> {
                self.0.chat(req, delta).await
            }
            fn audit_identity(&self) -> (String, String) {
                ("backup".into(), "backup-2".into())
            }
        }

        let home = says("Home.");
        let s = set(home.clone(), |_| {});
        let other = Arc::new(Backup(says("Backup.")));
        let id = s.add("Backup", OPENAI, other.clone());
        let req = || ChatRequest { messages: vec![Message::user("hi")], ..Default::default() };
        run(HERE, async {
            assert_eq!(s.main.chat(req(), &|_| {}).await.unwrap().message.text(), "Home.");
            assert_eq!(s.main.audit_identity(), home.audit_identity());
            accounts::note_limited(&s.store, SETTINGS, crate::util::now_ts() + 600).unwrap();
            assert_eq!(s.main.chat(req(), &|_| {}).await.unwrap().message.text(), "Backup.");
            assert_eq!(s.main.audit_identity(), other.audit_identity());
            assert_eq!(acting().unwrap().account, id);
            assert_eq!(as_chosen(s.main.chat(req(), &|_| {})).await.unwrap().message.text(), "Home.");
            assert_eq!(s.main.audit_identity(), home.audit_identity());
            assert!(acting().is_none());
        }).await;
        assert_eq!(home.requests.lock().unwrap().len(), 2);
        assert_eq!(other.0.requests.lock().unwrap().len(), 1);
    }

    #[tokio::test]
    async fn an_account_the_privacy_setting_leaves_out_gives_way_to_the_next_one() {
        struct At(&'static str, Arc<dyn Llm>);

        #[async_trait::async_trait]
        impl Llm for At {
            async fn chat(&self, req: ChatRequest, delta: DeltaFn<'_>) -> Result<ChatResponse> {
                self.1.chat(req, delta).await
            }
            fn audit_identity(&self) -> (String, String) {
                (self.0.into(), String::new())
            }
        }

        let s = set(Arc::new(At("http:127.0.0.1", Fails::new(DOWN))), |_| {});
        let away = says("From far away.");
        s.add("Away", OPENAI, Arc::new(At("http:api.openai.com", away.clone())));
        s.add("Near", "http://127.0.0.1:1234/v1", Arc::new(At("http:127.0.0.1", says("From this Mac."))));
        let (reply, _) = crate::model_policy::ModelPolicy::LocalOnly.scope(s.ask(HERE)).await;
        assert_eq!(reply.unwrap(), "From this Mac.");
        assert!(away.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn an_ai_asked_for_its_own_opinion_is_not_replaced() {
        let set = set(Fails::new(EXPIRED), |_| {});
        let other = Fails::new(DOWN);
        set.add("Other", "https://api.openai.com/v1", other.clone());
        let attended = Rule { attended: true, ..Default::default() };
        let (reply, by) = as_chosen(set.ask(attended)).await;
        assert!(format!("{:#}", reply.unwrap_err()).contains("401"), "the owner sees why this one did not answer");
        assert_eq!((other.asked(), by), (0, None));
        let _ = set.ask(attended).await;
        assert_eq!(other.asked(), 1, "an ordinary call does go on to it");
    }

    #[tokio::test]
    async fn a_pinned_call_does_not_inherit_the_previous_account() {
        let s = set(Fails::new(EXPIRED), |_| {});
        let id = s.add("Other", OPENAI, says("I can help."));
        run(HERE, async {
            let request = ChatRequest { messages: vec![Message::user("hi")], ..Default::default() };
            let answer = s.main.chat(request.clone(), &|_| {}).await.unwrap();
            assert_eq!(answer.message.text(), "I can help.");
            assert_eq!(acting().unwrap().account, id);
            assert!(as_chosen(s.main.chat(request, &|_| {})).await.is_err());
            assert!(acting().is_none());
            assert!(identity().is_none());
        }).await;
    }

    #[tokio::test]
    async fn an_expired_key_is_answered_by_the_next_account_and_not_tried_again_at_once() {
        let main = Fails::new(EXPIRED);
        let s = set(main.clone(), |_| {});
        let gpt = says("Hello.");
        let id = s.add("ChatGPT", OPENAI, gpt.clone());
        let (answer, by) = s.ask(HERE).await;
        assert_eq!(answer.unwrap(), "Hello.");
        let by = by.unwrap();
        assert_eq!((by.account.as_str(), by.why.as_str()), (id.as_str(), "OpenRouter did not accept its key, so ChatGPT answers"));
        assert_eq!(gpt.requests.lock().unwrap()[0].model, None, "a model's name belongs to the account it was chosen for");
        assert_eq!(trouble_now(&s.store, SETTINGS, &s.cfg()).as_deref(), Some("did not accept its key"));
        s.ask(HERE).await.0.unwrap();
        assert_eq!(main.asked(), 1, "straight to the one that works");
        accounts::clear_limit(&s.store, SETTINGS).unwrap();
        s.ask(HERE).await.0.unwrap();
        assert_eq!(main.asked(), 2, "a new key is tried first");
    }

    #[tokio::test]
    async fn a_nested_turn_keeps_the_parents_limits_and_restores_its_answer() {
        let s = set(Fails::new(EXPIRED), |_| {});
        let other = says("Backup.");
        let id = s.add("Other", OPENAI, other.clone());
        let request = || ChatRequest { messages: vec![Message::user("hi")], ..Default::default() };
        let rule = Rule { attended: true, own_limits: true };
        run(rule, async {
            assert_eq!(s.main.chat(request(), &|_| {}).await.unwrap().message.text(), "Backup.");
            let account = acting().unwrap();
            assert_eq!(account.account, id);
            assert_eq!(s.main.audit_identity(), other.audit_identity());
            accounts::clear_limit(&s.store, SETTINGS).unwrap();
            s.main.swap(Fails::new(USED_UP));
            turn(async {
                assert!(acting().is_none());
                assert_eq!(s.main.audit_identity().0, "unknown");
                let err = s.main.chat(request(), &|_| {}).await.unwrap_err();
                assert_eq!(err.to_string(), USED_UP);
                assert!(acting().is_none());
            }).await;
            s.main.swap(Fails::new(EXPIRED));
            as_chosen(turn(async {
                let err = s.main.chat(request(), &|_| {}).await.unwrap_err();
                assert_eq!(err.to_string(), EXPIRED);
                assert!(acting().is_none());
            })).await;
            assert_eq!(other.requests.lock().unwrap().len(), 1);
            assert_eq!(acting(), Some(account));
            assert_eq!(s.main.audit_identity(), other.audit_identity());
        }).await;
        assert!(acting().is_none());
        assert_eq!(s.main.audit_identity().0, "unknown");
    }

    #[tokio::test]
    async fn trouble_with_one_model_says_nothing_about_another() {
        let main = Fails::new(EXPIRED);
        let s = set(main.clone(), |_| {});
        s.add("ChatGPT", OPENAI, says("Hello."));
        s.ask(HERE).await.0.unwrap();
        let mut other = (*s.cfg()).clone();
        other.llm.model = "another/model".into();
        *s.live.write().unwrap() = Arc::new(other);
        s.ask(HERE).await.0.unwrap();
        assert_eq!(main.asked(), 2);
    }

    #[tokio::test]
    async fn it_goes_on_until_one_works_and_says_one_sentence_when_none_does() {
        let s = set(Fails::new(EXPIRED), |_| {});
        s.add("ChatGPT", OPENAI, Fails::new(DOWN));
        let gemini = s.add("Gemini", GEMINI, says("Hi."));
        assert_eq!(s.ask(HERE).await.0.unwrap(), "Hi.");
        test_clients::set(&gemini, Fails::new("all models failed; last error: [m] 402 Payment Required from https://x.example/v1: {}"));
        let (none, by) = s.ask(HERE).await;
        let none = none.unwrap_err().to_string();
        assert!(none.starts_with("None of your AI accounts can answer right now: ") && none.contains("OpenRouter did not accept its key") && none.contains("ChatGPT is having problems") && none.contains("Gemini is out of credit"), "{none}");
        assert!(!none.contains("401") && !none.contains('{') && by.is_none(), "{none}");
        assert_eq!(explain::for_user(&none), none);
    }

    #[tokio::test]
    async fn what_was_shared_is_told_to_each_model_as_it_can_take_it() {
        let on = |url: &str| {
            let mut c = Config::default();
            (c.llm.provider, c.llm.base_url) = ("http".into(), url.into());
            c
        };
        let (gpt, gemini) = (on(OPENAI), on(GEMINI));
        let part = |mime: &str| ImagePart { mime: mime.into(), data: vec![1] };
        let now = [Share::Audio { name: "memo.wav".into(), audio: part("audio/wav"), transcript: None }];
        let earlier = [Share::Image { name: "desk.png".into(), image: part("image/png") }];
        let written = |cfg: &Config| Message { images: [give(cfg, &earlier).media, give(cfg, &now).media].concat(), ..Message::user(format!("listen{}", give(cfg, &now).text)) };
        run(HERE, async {
            shared(&now, &earlier);
            turn(async {
                let req = ChatRequest { messages: vec![written(&gpt)], ..Default::default() };
                assert_eq!(fitted(&req, &gpt, &gemini).messages, req.messages);
            }).await;
            for (from, to) in [(&gpt, &gemini), (&gemini, &gpt)] {
                let req = ChatRequest { messages: vec![Message::user("before"), written(from), Message::assistant("ok")], ..Default::default() };
                assert_eq!(fitted(&req, from, to).messages, [Message::user("before"), written(to), Message::assistant("ok")]);
            }
            // Refused once in this turn: not sent again.
            let mut dropped = written(&gemini);
            dropped.images.clear();
            assert!(fitted(&ChatRequest { messages: vec![dropped], ..Default::default() }, &gemini, &gpt).messages[0].images.is_empty());
        })
        .await;
    }

    #[test]
    fn the_last_word_is_not_mistaken_for_a_limit() {
        let said = none_works(&[("ChatGPT".into(), "is at its limit for now".into()), ("Gemini".into(), "is out of credit".into())]).to_string();
        assert!(said.contains("ChatGPT is at its limit for now and Gemini is out of credit"), "{said}");
        assert_eq!(accounts::limit_from_error(&said, chrono::Local::now()), None);
    }

    #[tokio::test]
    async fn no_connection_is_said_as_that() {
        let s = set(Fails::new(OFFLINE), |_| {});
        s.add("ChatGPT", OPENAI, Fails::new(OFFLINE));
        assert!(s.ask(HERE).await.0.unwrap_err().to_string().contains("internet connection"));
    }

    #[tokio::test]
    async fn alone_or_switched_off_the_error_stays_as_it_was() {
        let s = set(Fails::new(EXPIRED), |_| {});
        assert_eq!(s.ask(HERE).await.0.unwrap_err().to_string(), EXPIRED);
        let s = set(Fails::new(EXPIRED), |c| c.llm.switch_accounts = false);
        let gpt = says("Hello.");
        s.add("ChatGPT", OPENAI, gpt.clone());
        assert_eq!(s.ask(HERE).await.0.unwrap_err().to_string(), EXPIRED);
        assert!(gpt.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn what_is_not_the_accounts_fault_stays_with_it() {
        for error in ["all models failed; last error: [m] 400 Bad Request from http://x/v1: maximum context length is 8192 tokens", "all models failed; last error: [m] 400 Bad Request from http://x/v1: image input is not supported", "something else"] {
            let s = set(Fails::new(error), |_| {});
            let gpt = says("Hello.");
            s.add("ChatGPT", OPENAI, gpt.clone());
            assert_eq!(s.ask(HERE).await.0.unwrap_err().to_string(), error);
            assert!(gpt.requests.lock().unwrap().is_empty(), "{error}");
        }
    }

    #[tokio::test]
    async fn a_reply_that_began_is_not_begun_again_by_another() {
        let s = set(Arc::new(Fails { with: "[m] the model's reply was cut off before it finished", says: "Well, ", asked: Mutex::new(0) }), |_| {});
        let gpt = says("Hello.");
        s.add("ChatGPT", OPENAI, gpt.clone());
        assert!(s.ask(HERE).await.0.is_err());
        assert!(gpt.requests.lock().unwrap().is_empty());
    }

    #[tokio::test]
    async fn a_model_of_ones_own_is_not_replaced_by_a_companys() {
        for home in ["localhost:11434", "127.0.0.2:1234", "0.0.0.0:1234", "[::1]:1234", "192.168.1.20:1234", "10.0.0.5", "172.16.3.4", "169.254.1.1", "100.101.102.103", "[fd00::5]:1234", "[fe80::1]", "studio.local:1234", "Studio.local.", "studio:1234", "studio.tail1234.ts.net"] {
            let s = set(Fails::new("all models failed; last error: [m] network error: refused"), |c| c.llm.base_url = format!("http://{home}/v1"));
            let gpt = says("Hello.");
            s.add("ChatGPT", OPENAI, gpt.clone());
            assert!(s.ask(HERE).await.0.is_err(), "{home}");
            assert!(gpt.requests.lock().unwrap().is_empty(), "{home}");
            s.add("Studio", "http://localhost:1234/v1", says("From here."));
            assert_eq!(s.ask(HERE).await.0.unwrap(), "From here.", "{home}");
        }
        for company in [OPENAI, GEMINI, "https://8.8.8.8/v1", "https://local.example.com/v1", "https://172.32.0.1/v1", ""] {
            assert!(!at_home(company), "{company}");
        }
        assert!(at_home("192.168.1.20:1234/v1") && at_home("studio:1234/v1"), "without http:// too");
    }

    #[tokio::test]
    async fn the_owners_spending_limit_holds_before_and_after_a_switch() {
        let spent = |s: &Set| crate::spending::change(&s.store, serde_json::from_str(r#"{"day": 0}"#).unwrap()).unwrap();
        // Billed by use, so the limit stops it before it is asked: nobody else is asked either.
        struct Billed(Arc<Fails>);
        #[async_trait::async_trait]
        impl Llm for Billed {
            async fn chat(&self, r: ChatRequest, d: DeltaFn<'_>) -> Result<ChatResponse> {
                self.0.chat(r, d).await
            }
            fn billed_model(&self) -> Option<&str> {
                Some("gpt-6.2-sol")
            }
        }
        let main = Fails::new(EXPIRED);
        let s = set(Arc::new(Billed(main.clone())), |_| {});
        let gpt = says("Hello.");
        s.add("ChatGPT", OPENAI, gpt.clone());
        spent(&s);
        assert!(crate::spending::is_stop(&s.ask(HERE).await.0.unwrap_err()));
        assert_eq!((main.asked(), gpt.requests.lock().unwrap().len()), (0, 0));
        // The one that would take over is billed, and the limit is spent.
        let s = set(Fails::new(EXPIRED), |_| {});
        let metered = SwappableLlm::new(Arc::new(Billed(Fails::new(DOWN))));
        metered.meter(s.store.clone());
        s.add("ChatGPT", OPENAI, Arc::new(metered));
        spent(&s);
        assert!(s.ask(HERE).await.0.unwrap_err().to_string().contains("ChatGPT is held by your spending limit"));
    }

    #[tokio::test]
    async fn a_usage_limit_is_left_to_whoever_decides_about_it() {
        for (own_limits, ask) in [(true, false), (false, true)] {
            let s = set(Fails::new(USED_UP), |c| if ask { c.inherit.on_limit = OnLimit::Ask });
            let gemini = says("Hi.");
            s.add("Gemini", GEMINI, gemini.clone());
            assert_eq!(s.ask(Rule { attended: true, own_limits }).await.0.unwrap_err().to_string(), USED_UP);
            assert!(gemini.requests.lock().unwrap().is_empty());
        }
        let s = set(Fails::new(USED_UP), |_| {});
        s.add("Gemini", GEMINI, says("Hi."));
        assert_eq!(s.ask(HERE).await.0.unwrap(), "Hi.");
        assert!(accounts::limited_until(&s.store, SETTINGS).unwrap() > crate::util::now_ts() + 2 * 3600);
    }

    #[tokio::test]
    async fn a_bots_own_account_is_backed_by_the_model_in_settings_only_with_a_key_the_owner_entered() {
        let s = set(says("Heron here."), |_| {});
        let id = s.add("ChatGPT", OPENAI, Fails::new(EXPIRED));
        let account = accounts::get(&s.store, &id).unwrap();
        let bot = |s: &Set| {
            let cfg = Arc::new(accounts::config_for(&s.cfg(), &account, None));
            OnAccount { own: accounts::client(&cfg, &s.store).unwrap(), cfg, settings: s.cfg(), main: Arc::new(Main(says("Heron here."))), store: s.store.clone() }
        };
        struct Main(Arc<ScriptedLlm>);
        #[async_trait::async_trait]
        impl Llm for Main {
            async fn chat(&self, r: ChatRequest, d: DeltaFn<'_>) -> Result<ChatResponse> {
                self.0.chat(r, d).await
            }
        }
        let request = || ChatRequest { messages: vec![Message::user("hi")], ..Default::default() };
        assert!(!route::settings_ready(&s.cfg()), "no key was entered");
        assert!(run(HERE, bot(&s).chat(request(), &|_| {})).await.unwrap_err().downcast_ref::<NoneWorks>().is_some());
        s.cfg().store_api_key("entered").unwrap();
        assert_eq!(run(HERE, bot(&s).chat(request(), &|_| {})).await.unwrap().message.text(), "Heron here.");
    }
}

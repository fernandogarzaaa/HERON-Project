//! Ordered provider failover for rate-limit and transient errors.
//!
//! When the primary provider returns HTTP 429, 500, 502, 503, 504, 529, or a classified
//! rate-limit, overloaded, or transient network error, the same call is tried on the next
//! entry of the owner's fallback chain (another account, or a local Ollama or MLX model).
//! Attempts are bounded. A provider that just failed stays in cooldown so later calls do not
//! hammer it. Client and auth errors (400, 401, 403) pass through: a bad key is shown, not hidden.
//!
//! Failover telemetry records from, to, a reason code, and a UTC timestamp. It never stores
//! API keys, auth headers, prompts, or raw credentials.

use crate::llm::{ChatRequest, ChatResponse, DeltaFn, Llm};
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

const CONFIG: &str = "provider_failover";
const KEEP_EVENTS: i64 = 200;
const DEFAULT_ATTEMPTS: u32 = 3;
const DEFAULT_COOLDOWN: u64 = 30;

/// One hop in the fallback chain. Keys stay in the owner's existing accounts, never here.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FallbackTarget {
    pub provider: String,
    pub model: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub base_url: String,
}

/// Failover as the owner set it. Off until they turn it on.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct FailoverConfig {
    pub enabled: bool,
    pub chain: Vec<FallbackTarget>,
    pub max_attempts: u32,
    pub cooldown_secs: u64,
}

impl Default for FailoverConfig {
    fn default() -> Self {
        Self { enabled: false, chain: Vec::new(), max_attempts: DEFAULT_ATTEMPTS, cooldown_secs: DEFAULT_COOLDOWN }
    }
}

/// One recorded hop. Safe to show: no secrets.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct FailoverEvent {
    pub from_provider: String,
    pub to_provider: String,
    pub reason_code: String,
    pub ts: i64,
}

/// How a failed call should be treated.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FailureKind {
    /// 400, 401, 403: the request or the key is wrong.
    Auth,
    /// 429, 5xx, 529, overloaded, timeout, network.
    Transient,
    /// Anything else: do not fail over.
    Other,
}

/// Classify a provider error from its text. Status codes in the message win.
pub fn classify(error: &str) -> (FailureKind, &'static str) {
    let lower = error.to_ascii_lowercase();
    if let Some(status) = status_in(error) {
        return match status {
            400 | 401 | 403 => (FailureKind::Auth, reason_for_status(status)),
            429 => (FailureKind::Transient, "http_429"),
            500 => (FailureKind::Transient, "http_500"),
            502 => (FailureKind::Transient, "http_502"),
            503 => (FailureKind::Transient, "http_503"),
            504 => (FailureKind::Transient, "http_504"),
            529 => (FailureKind::Transient, "http_529"),
            408 => (FailureKind::Transient, "timeout"),
            s if (500..600).contains(&s) => (FailureKind::Transient, "http_5xx"),
            _ => (FailureKind::Other, "other"),
        };
    }
    if contains_any(&lower, &["unauthorized", "invalid api key", "invalid_api_key", "authentication", "forbidden", "permission denied"]) {
        return (FailureKind::Auth, "auth");
    }
    if contains_any(&lower, &["rate limit", "rate_limit", "too many requests", "overloaded", "capacity"]) {
        return (FailureKind::Transient, "rate_limit");
    }
    if contains_any(&lower, &["timed out", "timeout", "network error", "connection reset", "connection refused", "temporarily unavailable"]) {
        return (FailureKind::Transient, "network");
    }
    (FailureKind::Other, "other")
}

fn reason_for_status(status: u16) -> &'static str {
    match status {
        400 => "http_400",
        401 => "http_401",
        403 => "http_403",
        _ => "auth",
    }
}

fn status_in(error: &str) -> Option<u16> {
    let bytes = error.as_bytes();
    for i in 0..bytes.len().saturating_sub(2) {
        if bytes[i].is_ascii_digit() && bytes[i + 1].is_ascii_digit() && bytes[i + 2].is_ascii_digit() {
            let before_ok = i == 0 || !bytes[i - 1].is_ascii_digit();
            let after_ok = i + 3 == bytes.len() || !bytes[i + 3].is_ascii_digit();
            if before_ok && after_ok {
                if let Ok(n) = error[i..i + 3].parse::<u16>() {
                    if (400..600).contains(&n) {
                        return Some(n);
                    }
                }
            }
        }
    }
    None
}

fn contains_any(text: &str, words: &[&str]) -> bool {
    words.iter().any(|w| text.contains(w))
}

fn clean_name(value: &str, what: &str) -> Result<String> {
    let value = value.trim();
    if value.is_empty() || value.len() > 200 || value.chars().any(char::is_control) {
        bail!("Name the {what}.");
    }
    if looks_secret(value) {
        bail!("The {what} looks like a credential and was not saved.");
    }
    Ok(value.to_string())
}

fn looks_secret(value: &str) -> bool {
    let lower = value.to_ascii_lowercase();
    lower.starts_with("sk-")
        || lower.starts_with("ghp_")
        || lower.starts_with("xai-")
        || value.starts_with("AKIA")
        || lower.contains("bearer ")
        || lower.contains("api_key")
}

/// The saved failover config, or the defaults (off).
pub fn config(store: &Store) -> Result<FailoverConfig> {
    let mut cfg: FailoverConfig = store.kv_read(CONFIG)?.map(|raw| serde_json::from_str(&raw)).transpose()?.unwrap_or_default();
    if cfg.max_attempts == 0 {
        cfg.max_attempts = DEFAULT_ATTEMPTS;
    }
    if cfg.cooldown_secs == 0 {
        cfg.cooldown_secs = DEFAULT_COOLDOWN;
    }
    Ok(cfg)
}

/// Save the failover chain after checking names. Credentials are refused.
pub fn save_config(store: &Store, mut cfg: FailoverConfig) -> Result<FailoverConfig> {
    if cfg.max_attempts == 0 || cfg.max_attempts > 8 {
        bail!("Use between 1 and 8 failover attempts.");
    }
    if cfg.cooldown_secs == 0 || cfg.cooldown_secs > 3_600 {
        bail!("Use a cooldown from 1 to 3600 seconds.");
    }
    if cfg.chain.len() > 8 {
        bail!("Keep the fallback chain to 8 providers.");
    }
    let mut chain = Vec::new();
    for hop in cfg.chain {
        let provider = clean_name(&hop.provider, "provider")?;
        let model = clean_name(&hop.model, "model")?;
        let base_url = hop.base_url.trim().to_string();
        if !base_url.is_empty() && (base_url.len() > 300 || looks_secret(&base_url) || base_url.chars().any(char::is_control)) {
            bail!("The fallback address is not usable.");
        }
        chain.push(FallbackTarget { provider, model, base_url });
    }
    cfg.chain = chain;
    store.kv_set(CONFIG, &serde_json::to_string(&cfg)?)?;
    Ok(cfg)
}

/// Persist one telemetry row. Values are names and a reason code only.
pub fn record_event(store: &Store, event: &FailoverEvent) -> Result<()> {
    let from = clean_name(&event.from_provider, "provider")?;
    let to = clean_name(&event.to_provider, "provider")?;
    let reason = clean_name(&event.reason_code, "reason")?;
    let ts = if event.ts > 0 { event.ts } else { crate::util::now_ts() };
    store.with_conn(|conn| {
        conn.execute(
            "INSERT INTO failover_events(from_provider, to_provider, reason_code, ts) VALUES (?1,?2,?3,?4)",
            rusqlite::params![from, to, reason, ts],
        )?;
        conn.execute(
            "DELETE FROM failover_events WHERE id NOT IN (SELECT id FROM failover_events ORDER BY id DESC LIMIT ?1)",
            [KEEP_EVENTS],
        )?;
        Ok(())
    })
}

/// Recent failover hops, newest first.
pub fn recent_events(store: &Store, limit: usize) -> Result<Vec<FailoverEvent>> {
    let limit = limit.clamp(1, 100) as i64;
    store.with_conn(|conn| {
        let mut st = conn.prepare("SELECT from_provider, to_provider, reason_code, ts FROM failover_events ORDER BY id DESC LIMIT ?1")?;
        let rows = st.query_map([limit], |r| {
            Ok(FailoverEvent { from_provider: r.get(0)?, to_provider: r.get(1)?, reason_code: r.get(2)?, ts: r.get(3)? })
        })?;
        rows.collect::<rusqlite::Result<Vec<_>>>().map_err(Into::into)
    })
}

struct CoolDowns(Mutex<HashMap<String, Instant>>);

fn cooldowns() -> &'static CoolDowns {
    static C: OnceLock<CoolDowns> = OnceLock::new();
    C.get_or_init(|| CoolDowns(Mutex::new(HashMap::new())))
}

/// Bare provider key: `anthropic:api.anthropic.com` and `anthropic` are the same hop.
/// HTTP identities keep their host so two OpenAI-compatible endpoints stay distinct.
pub fn canonical_provider(name: &str) -> String {
    let name = name.trim().to_ascii_lowercase();
    match name.split_once(':') {
        Some(("anthropic", _)) => "anthropic".into(),
        Some(("ollama", _)) => "ollama".into(),
        Some(("mlx", _)) => "mlx".into(),
        _ => name,
    }
}

/// True when `provider` is still cooling down after a transient failure.
pub fn in_cooldown(provider: &str) -> bool {
    let key = canonical_provider(provider);
    let map = cooldowns().0.lock().unwrap_or_else(|e| e.into_inner());
    map.get(&key).is_some_and(|until| Instant::now() < *until)
}

fn mark_cooldown(provider: &str, secs: u64) {
    let mut map = cooldowns().0.lock().unwrap_or_else(|e| e.into_inner());
    map.insert(canonical_provider(provider), Instant::now() + Duration::from_secs(secs));
}

/// A stand-in client for tests and for a configured hop.
pub struct NamedLlm {
    pub name: String,
    pub inner: Arc<dyn Llm>,
}

fn hop_base_url(base: &crate::config::Config, hop: &FallbackTarget) -> String {
    let provider = hop.provider.trim().to_ascii_lowercase();
    if !hop.base_url.trim().is_empty() {
        return hop.base_url.clone();
    }
    match provider.as_str() {
        "ollama" => "http://127.0.0.1:11434/v1".into(),
        "mlx" => "http://127.0.0.1:8080/v1".into(),
        "anthropic" => "https://api.anthropic.com".into(),
        _ => base.llm.base_url.clone(),
    }
}

fn hop_is_local(url: &str) -> bool {
    crate::llm::endpoint_is_local(url)
}

/// Build the hop's settings with the same key-to-server binding the primary client uses.
fn bind_hop(store: &Store, base: &crate::config::Config, hop: &FallbackTarget) -> Result<crate::config::Config> {
    let url = hop_base_url(base, hop);
    let hop_origin = crate::accounts::origin(&url);
    if let Some(origin) = hop_origin.as_ref() {
        for account in crate::accounts::list(store).unwrap_or_default() {
            if account.is_cli() || crate::accounts::origin(&account.base_url).as_ref() != Some(origin) {
                continue;
            }
            let cfg = crate::accounts::config_for(base, &account, Some(&hop.model));
            if !hop_is_local(&cfg.llm.base_url) && cfg.api_key().is_none() {
                bail!("The fallback address does not match the saved key.");
            }
            return Ok(cfg);
        }
    }

    let mut cfg = base.clone();
    let provider = hop.provider.trim().to_ascii_lowercase();
    cfg.llm.provider = match provider.as_str() {
        "ollama" | "mlx" | "http" | "" => "http".into(),
        "anthropic" => "anthropic".into(),
        other => other.into(),
    };
    cfg.llm.model = hop.model.clone();
    let primary_origin = crate::accounts::origin(&cfg.llm.base_url);
    if hop_origin != primary_origin {
        cfg.llm.account.clear();
        cfg.llm.move_to(url);
    } else if cfg.llm.base_url.trim_end_matches('/') != hop_base_url(base, hop).trim_end_matches('/') {
        cfg.llm.move_to(hop_base_url(base, hop));
    }

    if cfg.api_key().is_some() && cfg.llm.account.is_empty() && !cfg.llm.saved_key_fits() {
        bail!("The fallback address does not match the saved key.");
    }
    if !hop_is_local(&cfg.llm.base_url) && hop_origin != primary_origin && cfg.api_key().is_none() && base.api_key().is_some() {
        bail!("The fallback address does not match the saved key.");
    }
    if !cfg.llm.endpoint_takes_a_key() && cfg.api_key().is_some() {
        bail!("The fallback address does not match the saved key.");
    }
    Ok(cfg)
}

fn client_for(store: &Store, base: &crate::config::Config, hop: &FallbackTarget) -> Result<Arc<dyn Llm>> {
    #[cfg(test)]
    if let Some(fake) = test_hops::get(&hop.base_url) {
        return Ok(fake);
    }
    crate::llm::build(&bind_hop(store, base, hop)?)
}

#[cfg(test)]
mod test_hops {
    use super::*;

    fn map() -> &'static Mutex<HashMap<String, Arc<dyn Llm>>> {
        static MAP: OnceLock<Mutex<HashMap<String, Arc<dyn Llm>>>> = OnceLock::new();
        MAP.get_or_init(Default::default)
    }

    pub fn set(url: &str, llm: Arc<dyn Llm>) {
        map().lock().unwrap_or_else(|e| e.into_inner()).insert(url.into(), llm);
    }

    pub fn get(url: &str) -> Option<Arc<dyn Llm>> {
        map().lock().unwrap_or_else(|e| e.into_inner()).get(url).cloned()
    }

    pub fn clear(url: &str) {
        map().lock().unwrap_or_else(|e| e.into_inner()).remove(url);
    }
}

/// Skip a cooling primary and try the chain. `None` means the primary should still be called
/// (failover off, primary not cooling, or every candidate is cooling).
pub async fn try_skip_cooling_primary(
    store: &Store,
    cfg: &crate::config::Config,
    primary_name: &str,
    req: ChatRequest,
    on_delta: DeltaFn<'_>,
) -> Option<Result<(ChatResponse, (String, String))>> {
    let failover = config(store).ok()?;
    if !failover.enabled || failover.chain.is_empty() || !in_cooldown(primary_name) {
        return None;
    }
    let any_ready = failover.chain.iter().any(|hop| !in_cooldown(&hop.provider));
    if !any_ready {
        return None;
    }
    Some(run_chain(store, cfg, primary_name, req, on_delta, "cooldown", &failover).await)
}

/// After the primary failed: try the configured chain. `None` means failover does not apply
/// (off, auth error, or nothing left to try) and the original error should be returned.
pub async fn try_after_failure(
    store: &Store,
    cfg: &crate::config::Config,
    primary_name: &str,
    req: ChatRequest,
    on_delta: DeltaFn<'_>,
    error: &anyhow::Error,
) -> Option<Result<(ChatResponse, (String, String))>> {
    let failover = config(store).ok()?;
    if !failover.enabled || failover.chain.is_empty() {
        return None;
    }
    let (kind, reason) = classify(&error.to_string());
    match kind {
        FailureKind::Auth | FailureKind::Other => None,
        FailureKind::Transient => Some(run_chain(store, cfg, primary_name, req, on_delta, reason, &failover).await),
    }
}

async fn run_chain(
    store: &Store,
    cfg: &crate::config::Config,
    primary_name: &str,
    req: ChatRequest,
    on_delta: DeltaFn<'_>,
    reason: &str,
    failover: &FailoverConfig,
) -> Result<(ChatResponse, (String, String))> {
    mark_cooldown(primary_name, failover.cooldown_secs);
    let mut last = anyhow::anyhow!("every fallback provider failed");
    let mut attempts = 0u32;
    let mut from = canonical_provider(primary_name);
    for hop in &failover.chain {
        if attempts >= failover.max_attempts {
            break;
        }
        if in_cooldown(&hop.provider) {
            continue;
        }
        attempts += 1;
        let client = match client_for(store, cfg, hop) {
            Ok(c) => c,
            Err(e) => {
                last = e;
                continue;
            }
        };
        let identity = client.audit_identity();
        if !crate::spend_guardrails::is_local_model(&identity.0, &hop.model) {
            if let Err(e) = crate::spending::before(store, &hop.model) {
                last = e;
                continue;
            }
        }
        let mut next = req.clone();
        next.model = Some(hop.model.clone());
        let shown = std::sync::atomic::AtomicBool::new(false);
        let forward = |text: &str| {
            shown.store(true, std::sync::atomic::Ordering::Relaxed);
            on_delta(text);
        };
        match client.chat(next, &forward).await {
            Ok(resp) => {
                let answered = client.audit_identity();
                let _ = record_event(
                    store,
                    &FailoverEvent {
                        from_provider: from.clone(),
                        to_provider: canonical_provider(&hop.provider),
                        reason_code: reason.into(),
                        ts: crate::util::now_ts(),
                    },
                );
                return Ok((resp, answered));
            }
            Err(e) => {
                if shown.load(std::sync::atomic::Ordering::Relaxed) {
                    return Err(e);
                }
                let (kind, hop_reason) = classify(&e.to_string());
                match kind {
                    FailureKind::Auth => return Err(e),
                    FailureKind::Transient => {
                        mark_cooldown(&hop.provider, failover.cooldown_secs);
                        let to = canonical_provider(&hop.provider);
                        let _ = record_event(
                            store,
                            &FailoverEvent { from_provider: from.clone(), to_provider: to.clone(), reason_code: hop_reason.into(), ts: crate::util::now_ts() },
                        );
                        from = to;
                        last = e;
                    }
                    FailureKind::Other => {
                        last = e;
                    }
                }
            }
        }
    }
    Err(last)
}

/// Drive a chain of named clients. Used by tests so no network is needed.
pub async fn call_chain(
    store: &Store,
    hops: &[NamedLlm],
    req: ChatRequest,
    on_delta: DeltaFn<'_>,
    failover: &FailoverConfig,
) -> Result<ChatResponse> {
    if hops.is_empty() {
        bail!("no provider to call");
    }
    let mut last = anyhow::anyhow!("no provider answered");
    let mut attempts = 0u32;
    let mut from = hops[0].name.clone();
    for (i, hop) in hops.iter().enumerate() {
        if attempts >= failover.max_attempts.max(1) {
            break;
        }
        if i > 0 && in_cooldown(&hop.name) {
            continue;
        }
        if i == 0 && in_cooldown(&hop.name) && hops.len() > 1 {
            continue;
        }
        attempts += 1;
        let shown = std::sync::atomic::AtomicBool::new(false);
        let forward = |text: &str| {
            shown.store(true, std::sync::atomic::Ordering::Relaxed);
            on_delta(text);
        };
        match hop.inner.chat(req.clone(), &forward).await {
            Ok(resp) => {
                if i > 0 {
                    let _ = record_event(
                        store,
                        &FailoverEvent { from_provider: from.clone(), to_provider: hop.name.clone(), reason_code: "http_429".into(), ts: crate::util::now_ts() },
                    );
                }
                return Ok(resp);
            }
            Err(e) => {
                if shown.load(std::sync::atomic::Ordering::Relaxed) {
                    return Err(e);
                }
                let (kind, reason) = classify(&e.to_string());
                match kind {
                    FailureKind::Auth => return Err(e),
                    FailureKind::Transient | FailureKind::Other if i + 1 < hops.len() && kind == FailureKind::Transient => {
                        mark_cooldown(&hop.name, failover.cooldown_secs.max(1));
                        if i + 1 < hops.len() {
                            let _ = record_event(
                                store,
                                &FailoverEvent {
                                    from_provider: hop.name.clone(),
                                    to_provider: hops[i + 1].name.clone(),
                                    reason_code: reason.into(),
                                    ts: crate::util::now_ts(),
                                },
                            );
                        }
                        from = hop.name.clone();
                        last = e;
                    }
                    FailureKind::Transient | FailureKind::Other => {
                        last = e;
                    }
                }
            }
        }
    }
    Err(last)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::{Message, Usage};
    use async_trait::async_trait;
    use std::sync::atomic::{AtomicUsize, Ordering};

    struct Script {
        name: &'static str,
        fail: Option<&'static str>,
        hits: AtomicUsize,
    }

    #[async_trait]
    impl Llm for Script {
        async fn chat(&self, _req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            self.hits.fetch_add(1, Ordering::SeqCst);
            if let Some(err) = self.fail {
                bail!("{err}");
            }
            on_delta(self.name);
            Ok(ChatResponse { message: Message::assistant(self.name), usage: Usage { prompt_tokens: 3, completion_tokens: 1, ..Default::default() }, model: self.name.into() })
        }
        fn audit_identity(&self) -> (String, String) {
            (self.name.into(), String::new())
        }
    }

    fn hop(name: &'static str, fail: Option<&'static str>) -> (NamedLlm, Arc<Script>) {
        let script = Arc::new(Script { name, fail, hits: AtomicUsize::new(0) });
        (NamedLlm { name: name.into(), inner: script.clone() }, script)
    }

    fn req() -> ChatRequest {
        ChatRequest { messages: vec![Message::user("hi")], ..Default::default() }
    }

    #[test]
    fn classifies_retryable_and_auth_errors() {
        assert_eq!(classify("[m] 429 Too Many Requests from https://api.example: slow").0, FailureKind::Transient);
        assert_eq!(classify("[m] 503 Service Unavailable from https://api.example: down").1, "http_503");
        assert_eq!(classify("[m] 529 overloaded").1, "http_529");
        assert_eq!(classify("network error: connection reset").0, FailureKind::Transient);
        assert_eq!(classify("[m] 401 Unauthorized from https://api.example: bad key").0, FailureKind::Auth);
        assert_eq!(classify("[m] 403 Forbidden from https://api.example: no").0, FailureKind::Auth);
        assert_eq!(classify("[m] 400 Bad Request from https://api.example: nope").0, FailureKind::Auth);
        assert_eq!(classify("the prompt is too long").0, FailureKind::Other);
    }

    #[tokio::test]
    async fn fails_over_from_429_to_the_secondary_and_then_to_ollama() {
        let store = Store::in_memory().unwrap();
        let (primary, _) = hop("openai-fo", Some("[gpt] 429 Too Many Requests from https://api.openai.com/v1: rate limited"));
        let (secondary, sec) = hop("anthropic-fo", Some("[claude] 503 Service Unavailable from https://api.anthropic.com: down"));
        let (local, loc) = hop("ollama-fo", None);
        let cfg = FailoverConfig { enabled: true, chain: vec![], max_attempts: 3, cooldown_secs: 30 };
        let resp = call_chain(&store, &[primary, secondary, local], req(), &|_| {}, &cfg).await.unwrap();
        assert_eq!(resp.message.text(), "ollama-fo");
        assert_eq!(sec.hits.load(Ordering::SeqCst), 1);
        assert_eq!(loc.hits.load(Ordering::SeqCst), 1);
        let events = recent_events(&store, 10).unwrap();
        assert!(events.iter().any(|e| e.from_provider == "openai-fo" && e.to_provider == "anthropic-fo"));
        assert!(events.iter().any(|e| e.from_provider == "anthropic-fo" && e.to_provider == "ollama-fo"));
        let dumped = serde_json::to_string(&events).unwrap();
        assert!(!dumped.contains("sk-"));
        assert!(!dumped.contains("Bearer"));
        assert!(!dumped.contains("api_key"));
    }

    #[tokio::test]
    async fn auth_errors_are_not_failed_over() {
        let store = Store::in_memory().unwrap();
        let (primary, pri) = hop("openai-auth", Some("[gpt] 401 Unauthorized from https://api.openai.com/v1: invalid api key"));
        let (secondary, sec) = hop("ollama-auth", None);
        let cfg = FailoverConfig { enabled: true, chain: vec![], max_attempts: 3, cooldown_secs: 30 };
        let err = call_chain(&store, &[primary, secondary], req(), &|_| {}, &cfg).await.unwrap_err();
        assert!(err.to_string().contains("401"), "{err}");
        assert_eq!(pri.hits.load(Ordering::SeqCst), 1);
        assert_eq!(sec.hits.load(Ordering::SeqCst), 0);
        assert!(recent_events(&store, 10).unwrap().is_empty());
    }

    #[tokio::test]
    async fn cooldown_skips_a_provider_that_just_failed() {
        let store = Store::in_memory().unwrap();
        let (primary, pri) = hop("openai-cool", Some("[gpt] 429 Too Many Requests from https://api.openai.com/v1: rate limited"));
        let (local, loc) = hop("mlx-cool", None);
        let cfg = FailoverConfig { enabled: true, chain: vec![], max_attempts: 3, cooldown_secs: 60 };
        call_chain(&store, &[primary, local], req(), &|_| {}, &cfg).await.unwrap();
        assert!(in_cooldown("openai-cool"));
        let (primary2, pri2) = hop("openai-cool", Some("[gpt] 429 Too Many Requests from https://api.openai.com/v1: rate limited"));
        let (local2, loc2) = hop("mlx-cool", None);
        call_chain(&store, &[primary2, local2], req(), &|_| {}, &cfg).await.unwrap();
        assert_eq!(pri.hits.load(Ordering::SeqCst), 1);
        assert_eq!(pri2.hits.load(Ordering::SeqCst), 0, "the cooling primary is not hammered");
        assert_eq!(loc.hits.load(Ordering::SeqCst) + loc2.hits.load(Ordering::SeqCst), 2);
    }

    #[test]
    fn saved_config_refuses_credentials_and_events_stay_clean() {
        let store = Store::in_memory().unwrap();
        let err = save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "openai".into(), model: "sk-abcdefghijklmnopqrstuvwxyz".into(), base_url: String::new() }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap_err();
        assert!(err.to_string().contains("credential"), "{err}");
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![
                    FallbackTarget { provider: "anthropic".into(), model: "claude-haiku-5-5".into(), base_url: String::new() },
                    FallbackTarget { provider: "ollama".into(), model: "llama3".into(), base_url: String::new() },
                ],
                max_attempts: 3,
                cooldown_secs: 15,
            },
        )
        .unwrap();
        record_event(&store, &FailoverEvent { from_provider: "openai".into(), to_provider: "ollama".into(), reason_code: "http_429".into(), ts: 1 }).unwrap();
        let events = recent_events(&store, 5).unwrap();
        assert_eq!(events[0].reason_code, "http_429");
        let dumped = serde_json::to_string(&events).unwrap();
        for secret in ["sk-", "ghp_", "xai-", "AKIA", "Bearer", "Authorization"] {
            assert!(!dumped.contains(secret), "{dumped}");
        }
        assert_eq!(canonical_provider("anthropic:api.anthropic.com"), "anthropic");
        assert_eq!(canonical_provider("http:127.0.0.1"), "http:127.0.0.1");
    }

    struct BusyThenOk {
        hits: AtomicUsize,
        identity: String,
    }

    #[async_trait]
    impl Llm for BusyThenOk {
        async fn chat(&self, _req: ChatRequest, _on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            self.hits.fetch_add(1, Ordering::SeqCst);
            bail!("[bot] 429 Too Many Requests from https://api.example: rate limited");
        }
        fn audit_identity(&self) -> (String, String) {
            (self.identity.clone(), String::new())
        }
    }

    async fn local_ok() -> String {
        use axum::{routing::post, Json, Router};
        let app = Router::new().route(
            "/v1/chat/completions",
            post(|| async {
                Json(serde_json::json!({"model": "local-ok", "choices": [{"index": 0, "message": {"role": "assistant", "content": "from fallback"}, "finish_reason": "stop"}]}))
            }),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/v1", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        url
    }

    fn live_client(store: &Store, cfg: &crate::config::Config, inner: Arc<dyn Llm>) -> crate::llm::SwappableLlm {
        let llm = crate::llm::SwappableLlm::new(inner);
        llm.meter_and_stand_by(store.clone(), cfg.clone());
        llm
    }

    #[tokio::test]
    async fn a_bot_account_client_fails_over_on_429_and_credits_the_answering_provider() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let url = local_ok().await;
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "http".into(), model: "local-ok".into(), base_url: url }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        let identity = format!("http:bot-failover-{}", uuid::Uuid::new_v4().simple());
        let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity: identity.clone() });
        let llm = live_client(&store, &cfg, primary.clone());
        crate::llm::answering(async {
            let resp = llm.chat(req(), &|_| {}).await.unwrap();
            assert!(resp.message.text().contains("from fallback"), "{}", resp.message.text());
            assert_eq!(primary.hits.load(Ordering::SeqCst), 1);
            let report = crate::spend_guardrails::report(&store).unwrap();
            assert!(report.utc.calls >= 1, "{report:?}");
            let (provider, model): (String, String) = store
                .with_conn(|conn| Ok(conn.query_row("SELECT provider, model FROM spend_events ORDER BY id DESC LIMIT 1", [], |r| Ok((r.get(0)?, r.get(1)?)))?))
                .unwrap();
            assert_eq!(provider, "http:127.0.0.1", "spend is credited to the provider that answered");
            assert_eq!(model, "local-ok", "spend is credited to the model that answered");
            let usage_model: String = store.with_conn(|conn| Ok(conn.query_row("SELECT model FROM usage ORDER BY day DESC LIMIT 1", [], |r| r.get(0))?)).unwrap();
            assert_eq!(usage_model, "local-ok");
            assert_eq!(llm.audit_identity(), ("http:127.0.0.1".into(), String::new()), "the activity identity names the provider that answered");
            assert!(in_cooldown(&identity));
            let again = llm.chat(req(), &|_| {}).await.unwrap();
            assert!(again.message.text().contains("from fallback"));
            assert_eq!(primary.hits.load(Ordering::SeqCst), 1, "cooldown skips the rate-limited primary");
        })
        .await;
    }

    async fn counting_ok() -> (String, Arc<AtomicUsize>) {
        use axum::{routing::post, Json, Router};
        let hits = Arc::new(AtomicUsize::new(0));
        let seen = hits.clone();
        let app = Router::new().route(
            "/v1/chat/completions",
            post(move || {
                let seen = seen.clone();
                async move {
                    seen.fetch_add(1, Ordering::SeqCst);
                    Json(serde_json::json!({"model": "local-ok", "choices": [{"index": 0, "message": {"role": "assistant", "content": "from fallback"}, "finish_reason": "stop"}]}))
                }
            }),
        );
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}/v1", listener.local_addr().unwrap());
        tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
        (url, hits)
    }

    #[tokio::test]
    async fn a_fallback_hop_does_not_take_a_key_saved_for_another_server() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let primary_url = local_ok().await;
        cfg.llm.provider = "http".into();
        cfg.llm.base_url = primary_url.clone();
        cfg.llm.model = "primary".into();
        cfg.store_api_key("sk-primary-only").unwrap();
        cfg.llm.key_saved_for = crate::accounts::origin(&primary_url).unwrap();
        let (fallback_url, fallback_hits) = counting_ok().await;
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "http".into(), model: "other".into(), base_url: "https://other-provider.example/v1".into() }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        let hop = FallbackTarget { provider: "http".into(), model: "other".into(), base_url: "https://other-provider.example/v1".into() };
        let err = bind_hop(&store, &cfg, &hop).unwrap_err();
        assert!(err.to_string().contains("does not match the saved key"), "{err}");
        let local_hop = FallbackTarget { provider: "http".into(), model: "local-ok".into(), base_url: fallback_url.clone() };
        let bound = bind_hop(&store, &cfg, &local_hop).unwrap();
        assert_eq!(bound.api_key(), None, "a local hop does not receive the primary key");
        let mut earlier = cfg.clone();
        earlier.llm.key_saved_for.clear();
        let err = bind_hop(&store, &earlier, &hop).unwrap_err();
        assert!(err.to_string().contains("does not match the saved key"), "{err}");
        let bound = bind_hop(&store, &earlier, &local_hop).unwrap();
        assert_eq!(bound.api_key(), None, "move_to stamps the earlier saved key to the primary origin");
        assert_eq!(bound.llm.key_saved_for, crate::accounts::origin(&primary_url).unwrap());
        let identity = format!("http:bind-{}", uuid::Uuid::new_v4().simple());
        let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity });
        let llm = live_client(&store, &cfg, primary.clone());
        let failed = llm.chat(req(), &|_| {}).await.unwrap_err();
        assert!(failed.to_string().contains("does not match the saved key") || failed.to_string().contains("429"), "{failed}");
        assert_eq!(fallback_hits.load(Ordering::SeqCst), 0);
        assert_eq!(primary.hits.load(Ordering::SeqCst), 1);
    }

    struct StreamsThenBusy {
        hits: AtomicUsize,
        identity: String,
    }

    #[async_trait]
    impl Llm for StreamsThenBusy {
        async fn chat(&self, _req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            self.hits.fetch_add(1, Ordering::SeqCst);
            on_delta("partial");
            bail!("[bot] 429 Too Many Requests from https://api.example: rate limited");
        }
        fn audit_identity(&self) -> (String, String) {
            (self.identity.clone(), String::new())
        }
    }

    #[tokio::test]
    async fn a_mid_stream_error_does_not_fail_over() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let (url, fallback_hits) = counting_ok().await;
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "http".into(), model: "local-ok".into(), base_url: url }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        let identity = format!("http:stream-{}", uuid::Uuid::new_v4().simple());
        let primary = Arc::new(StreamsThenBusy { hits: AtomicUsize::new(0), identity });
        let llm = live_client(&store, &cfg, primary.clone());
        let err = llm.chat(req(), &|_| {}).await.unwrap_err();
        assert!(err.to_string().contains("429"), "{err}");
        assert_eq!(primary.hits.load(Ordering::SeqCst), 1);
        assert_eq!(fallback_hits.load(Ordering::SeqCst), 0, "a partial reply is not started again on the fallback");
    }

    #[tokio::test]
    async fn a_pinned_or_reviewer_call_does_not_fail_over() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let (url, fallback_hits) = counting_ok().await;
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "http".into(), model: "local-ok".into(), base_url: url }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        let identity = format!("http:pin-{}", uuid::Uuid::new_v4().simple());
        let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity });
        let llm = live_client(&store, &cfg, primary.clone());
        let pinned = ChatRequest { messages: vec![Message::user("hi")], model: Some("reviewer-model".into()), ..Default::default() };
        let err = llm.chat(pinned, &|_| {}).await.unwrap_err();
        assert!(err.to_string().contains("429"), "{err}");
        assert_eq!(fallback_hits.load(Ordering::SeqCst), 0);
        let chosen = crate::llm::standby::as_chosen(llm.chat(req(), &|_| {})).await.unwrap_err();
        assert!(chosen.to_string().contains("429"), "{chosen}");
        assert_eq!(fallback_hits.load(Ordering::SeqCst), 0, "a second opinion stays on the chosen model");
        assert_eq!(primary.hits.load(Ordering::SeqCst), 2);
    }

    struct RemoteHop {
        hits: AtomicUsize,
        identity: String,
        cli_version: String,
    }

    #[async_trait]
    impl Llm for RemoteHop {
        async fn chat(&self, _req: ChatRequest, _on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            self.hits.fetch_add(1, Ordering::SeqCst);
            Ok(ChatResponse {
                message: Message::assistant("from remote ollama"),
                usage: Usage { prompt_tokens: 1_000_000, completion_tokens: 1_000_000, ..Default::default() },
                model: "remote-ollama".into(),
            })
        }
        fn audit_identity(&self) -> (String, String) {
            (self.identity.clone(), self.cli_version.clone())
        }
    }

    #[tokio::test]
    async fn a_remote_ollama_hop_is_priced_and_records_the_answering_host() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        crate::spend_guardrails::save_price(&store, "remote-ollama", Some(crate::spend_guardrails::TokenPrice { input: 1.0, output: 2.0 })).unwrap();
        let host = format!("remote-{}.example", uuid::Uuid::new_v4().simple());
        let url = format!("https://{host}/v1");
        let hop = Arc::new(RemoteHop { hits: AtomicUsize::new(0), identity: format!("http:{host}"), cli_version: "cli-remote".into() });
        super::test_hops::set(&url, hop.clone());
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "ollama".into(), model: "remote-ollama".into(), base_url: url.clone() }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        assert!(!crate::spend_guardrails::is_local_model(&format!("http:{host}"), "remote-ollama"));
        assert!(!crate::spend_guardrails::is_local_model("http:remote.example", "ollama/llama3"));
        let (remote_cost, priced) = crate::spend_guardrails::estimate_cost(&store, "http:remote.example", "remote-ollama", 1_000_000, 1_000_000).unwrap();
        assert!(priced && remote_cost > 0.0, "{remote_cost}");
        let identity = format!("http:remote-ollama-{}", uuid::Uuid::new_v4().simple());
        let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity });
        let llm = live_client(&store, &cfg, primary.clone());
        crate::llm::answering(async {
            let resp = llm.chat(req(), &|_| {}).await.unwrap();
            super::test_hops::clear(&url);
            assert!(resp.message.text().contains("from remote ollama"), "{}", resp.message.text());
            assert_eq!(hop.hits.load(Ordering::SeqCst), 1);
            assert_eq!(llm.audit_identity(), (format!("http:{host}"), "cli-remote".into()));
            let (provider, cost): (String, f64) = store
                .with_conn(|conn| Ok(conn.query_row("SELECT provider, estimated_cost_usd FROM spend_events ORDER BY id DESC LIMIT 1", [], |r| Ok((r.get(0)?, r.get(1)?)))?))
                .unwrap();
            assert_eq!(provider, format!("http:{host}"));
            assert!(cost > 0.0, "a remote ollama hop is priced, not treated as local: {cost}");
            let logged: String = store.with_conn(|conn| Ok(conn.query_row("SELECT host FROM egress_log WHERE surface='model' ORDER BY id DESC LIMIT 1", [], |r| r.get(0))?)).unwrap();
            assert_eq!(logged, host);
        })
        .await;
    }

    struct SplitPrimary {
        barrier: Arc<tokio::sync::Barrier>,
        identity: String,
        hits: AtomicUsize,
    }

    #[async_trait]
    impl Llm for SplitPrimary {
        async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
            self.hits.fetch_add(1, Ordering::SeqCst);
            self.barrier.wait().await;
            let text = req.messages.last().map(|m| m.text()).unwrap_or_default();
            if text.contains("failover") {
                bail!("[bot] 429 Too Many Requests from https://api.example: rate limited");
            }
            on_delta("from primary");
            Ok(ChatResponse {
                message: Message::assistant("from primary"),
                usage: Usage { prompt_tokens: 4, completion_tokens: 2, ..Default::default() },
                model: "primary-ok".into(),
            })
        }
        fn audit_identity(&self) -> (String, String) {
            (self.identity.clone(), "cli-primary".into())
        }
    }

    #[tokio::test]
    async fn overlapping_turns_keep_their_own_answering_provider_and_model() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let fallback_host = format!("fallback-{}.example", uuid::Uuid::new_v4().simple());
        let fallback_url = format!("https://{fallback_host}/v1");
        let hop = Arc::new(RemoteHop { hits: AtomicUsize::new(0), identity: format!("http:{fallback_host}"), cli_version: "cli-fallback".into() });
        super::test_hops::set(&fallback_url, hop.clone());
        save_config(
            &store,
            FailoverConfig {
                enabled: true,
                chain: vec![FallbackTarget { provider: "http".into(), model: "remote-ollama".into(), base_url: fallback_url.clone() }],
                max_attempts: 3,
                cooldown_secs: 30,
            },
        )
        .unwrap();
        let primary_host = format!("primary-{}.example", uuid::Uuid::new_v4().simple());
        let barrier = Arc::new(tokio::sync::Barrier::new(2));
        let answered = Arc::new(tokio::sync::Barrier::new(2));
        let primary = Arc::new(SplitPrimary { barrier: barrier.clone(), identity: format!("http:{primary_host}"), hits: AtomicUsize::new(0) });
        let llm = Arc::new(live_client(&store, &cfg, primary.clone()));

        let failover_turn = {
            let llm = llm.clone();
            let store = store.clone();
            let workspace = dir.path().to_path_buf();
            let answered = answered.clone();
            async move {
                crate::spending::as_bot("bot-failover".into(), crate::spend_guardrails::as_routine("routine-failover".into(), crate::llm::standby::run(crate::llm::standby::Rule { attended: true, ..Default::default() }, async move {
                    let frame = crate::agent::RunFrame::new("turn:failover".into(), workspace, store.clone(), Arc::new(|_| {}));
                    crate::agent::in_run(frame, async move {
                        let span = crate::trace::begin_routed_model(&store, "s-failover", "asked", &llm.requested_provider(), Some("overlap"), false);
                        let req = ChatRequest { messages: vec![Message::user("please failover")], ..Default::default() };
                        let resp = llm.chat(req, &|_| {}).await.unwrap();
                        answered.wait().await;
                        let (provider, cli_version) = llm.audit_identity();
                        if let Some(span) = span {
                            crate::trace::finish_model(&store, &span, true, &resp.usage, 1, None, Some((&resp.model, &provider)));
                        }
                        store.audit_row(&crate::store::AuditRow { session_id: "s-failover", tool: "chat", args: "failover", decision: "ok", result: resp.message.text(), provider: &provider, cli_version: &cli_version, tainted: false });
                        (resp, provider, cli_version)
                    })
                    .await
                })))
                .await
            }
        };
        let primary_turn = {
            let llm = llm.clone();
            let store = store.clone();
            let workspace = dir.path().to_path_buf();
            let answered = answered.clone();
            async move {
                crate::spending::as_bot("bot-primary".into(), crate::spend_guardrails::as_routine("routine-primary".into(), crate::llm::standby::run(crate::llm::standby::Rule { attended: true, ..Default::default() }, async move {
                    let frame = crate::agent::RunFrame::new("turn:primary".into(), workspace, store.clone(), Arc::new(|_| {}));
                    crate::agent::in_run(frame, async move {
                        let span = crate::trace::begin_routed_model(&store, "s-primary", "asked", &llm.requested_provider(), Some("overlap"), false);
                        let req = ChatRequest { messages: vec![Message::user("please stay")], ..Default::default() };
                        let resp = llm.chat(req, &|_| {}).await.unwrap();
                        answered.wait().await;
                        let (provider, cli_version) = llm.audit_identity();
                        if let Some(span) = span {
                            crate::trace::finish_model(&store, &span, true, &resp.usage, 1, None, Some((&resp.model, &provider)));
                        }
                        store.audit_row(&crate::store::AuditRow { session_id: "s-primary", tool: "chat", args: "primary", decision: "ok", result: resp.message.text(), provider: &provider, cli_version: &cli_version, tainted: false });
                        (resp, provider, cli_version)
                    })
                    .await
                })))
                .await
            }
        };

        let (failover, primary_ok) = tokio::join!(failover_turn, primary_turn);
        super::test_hops::clear(&fallback_url);
        assert!(failover.0.message.text().contains("from remote ollama"), "{}", failover.0.message.text());
        assert!(primary_ok.0.message.text().contains("from primary"), "{}", primary_ok.0.message.text());
        assert_eq!(failover.1, format!("http:{fallback_host}"));
        assert_eq!(failover.2, "cli-fallback");
        assert_eq!(primary_ok.1, format!("http:{primary_host}"));
        assert_eq!(primary_ok.2, "cli-primary");
        assert_eq!(primary.hits.load(Ordering::SeqCst), 2);
        assert_eq!(hop.hits.load(Ordering::SeqCst), 1);

        let audits = store.audit_log(10).unwrap();
        let failover_audit = audits.iter().find(|row| row.session_id == "s-failover").expect("failover activity");
        let primary_audit = audits.iter().find(|row| row.session_id == "s-primary").expect("primary activity");
        assert_eq!(failover_audit.provider, format!("http:{fallback_host}"));
        assert_eq!(failover_audit.cli_version, "cli-fallback");
        assert_eq!(primary_audit.provider, format!("http:{primary_host}"));
        assert_eq!(primary_audit.cli_version, "cli-primary");

        let failover_trace = crate::trace::get(&store, "turn:failover").unwrap().unwrap();
        let primary_trace = crate::trace::get(&store, "turn:primary").unwrap().unwrap();
        let failover_step = failover_trace.steps.iter().find(|s| s.kind == "llm_response").expect("failover trace");
        let primary_step = primary_trace.steps.iter().find(|s| s.kind == "llm_response").expect("primary trace");
        assert_eq!(failover_step.provider.as_deref(), Some(format!("http:{fallback_host}").as_str()));
        assert_eq!(failover_step.model.as_deref(), Some("remote-ollama"));
        assert_eq!(primary_step.provider.as_deref(), Some(format!("http:{primary_host}").as_str()));
        assert_eq!(primary_step.model.as_deref(), Some("primary-ok"));

        let spend: Vec<(String, String, String, Option<String>)> = store
            .with_conn(|conn| {
                let mut st = conn.prepare("SELECT bot_id, provider, model, routine_id FROM spend_events ORDER BY id")?;
                let rows = st.query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?;
                Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
            })
            .unwrap();
        assert!(spend.iter().any(|(bot, provider, model, routine)| bot == "bot-failover" && provider == &format!("http:{fallback_host}") && model == "remote-ollama" && routine.as_deref() == Some("routine-failover")), "{spend:?}");
        assert!(spend.iter().any(|(bot, provider, model, routine)| bot == "bot-primary" && provider == &format!("http:{primary_host}") && model == "primary-ok" && routine.as_deref() == Some("routine-primary")), "{spend:?}");

        let egress: Vec<String> = store.with_conn(|conn| {
            let mut st = conn.prepare("SELECT host FROM egress_log WHERE surface='model' ORDER BY id")?;
            let rows = st.query_map([], |r| r.get(0))?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        }).unwrap();
        assert!(egress.iter().any(|host| host == &fallback_host), "{egress:?}");
        assert!(egress.iter().any(|host| host == &primary_host), "{egress:?}");
        assert_eq!(llm.audit_identity(), (format!("http:{primary_host}"), "cli-primary".into()), "outside a turn the client reports its own identity");
    }
}

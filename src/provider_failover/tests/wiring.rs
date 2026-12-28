use super::*;
use crate::agent::{null_sink, tests::agent_with, Session};
use crate::llm::ScriptedLlm;
use crate::permissions::{DenyAll, Mode};
use axum::{routing::post, Json, Router};
use serde_json::{json, Value};

#[test]
fn monthly_and_daily_spend_agree_on_which_addresses_are_local() {
    let store = Store::in_memory().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.llm.model = "model-without-published-price".into();
    cfg.llm.provider = "http".into();
    for (url, local) in [
        ("http://127.0.0.2:8080/v1", true),
        ("http://[::1]:8080/v1", true),
        ("https://LOCALHOST/v1", true),
        ("https://localhost.models.example/v1", false),
        ("https://models.example/v1?service=http://localhost", false),
    ] {
        cfg.llm.base_url = url.to_string();
        let client = crate::llm::HttpLlm::from_config(&cfg).unwrap();
        assert_eq!(client.billed_model().is_none(), local, "{url}");
        assert_eq!(crate::spending::report(&store, &cfg).unwrap().unpriced.is_empty(), local, "{url}");
        assert_eq!(crate::spend_guardrails::is_local_model(&client.audit_identity().0, &cfg.llm.model), local, "{url}");
        assert_eq!(crate::spend_guardrails::is_local_model(url, &cfg.llm.model), local, "{url}");
    }
}

#[test]
fn a_preset_uses_its_own_address_and_transport() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let store = Store::in_memory().unwrap();
    cfg.llm.provider = "http".into();
    cfg.llm.base_url = "https://original.example/v1".into();
    let target = FallbackTarget { provider: "openai".into(), model: "chosen".into(), base_url: String::new() };
    let bound = bind_hop(&store, &cfg, &target).unwrap();
    assert_eq!(bound.llm.base_url, "https://api.openai.com/v1");
    assert_eq!(bound.llm.provider, "http");
    assert_eq!(bound.llm.model, "chosen");
}

#[test]
fn a_subscription_hop_does_not_select_a_saved_http_account() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let store = Store::in_memory().unwrap();
    cfg.llm.base_url = "https://original.example/v1".into();
    let draft = crate::accounts::Draft {
        name: "HTTP backup".into(), provider: "http".into(), model: "other".into(),
        base_url: cfg.llm.base_url.clone(), key: Some("synthetic-matched".into()), ..Default::default()
    };
    crate::accounts::create(&cfg, &store, &draft).unwrap();
    let target = FallbackTarget { provider: "codex-cli".into(), model: "chosen".into(), base_url: String::new() };
    let bound = bind_hop(&store, &cfg, &target).unwrap();
    assert_eq!(bound.llm.provider, "codex-cli");
    assert_eq!(bound.llm.cli_model, "chosen");
    assert!(bound.llm.account.is_empty());
}

#[tokio::test]
async fn a_failed_hop_never_sends_the_primary_model_list_to_a_different_service() {
    let seen = Arc::new(Mutex::new(Vec::<String>::new()));
    let calls = seen.clone();
    let app = Router::new().route("/v1/chat/completions", post(move |Json(request): Json<Value>| async move {
        calls.lock().unwrap().push(request["model"].as_str().unwrap().to_owned());
        axum::http::StatusCode::NOT_FOUND
    }));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base_url = format!("http://{}/v1", listener.local_addr().unwrap());
    let server = tokio::spawn(async move { axum::serve(listener, app).await });
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.llm.max_retries = 0;
    cfg.llm.fallback_models = vec!["other-service-only".into()];
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let target = FallbackTarget { provider: "http".into(), model: "dedicated".into(), base_url };
    save_config(&store, FailoverConfig { enabled: true, chain: vec![target], ..Default::default() }).unwrap();
    let identity = format!("http:hop-{}", uuid::Uuid::new_v4().simple());
    let llm = live_client(&store, &cfg, Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity }));
    let failed = llm.chat(req(), &|_| {}).await.unwrap_err();
    server.abort();
    assert!(failed.to_string().contains("404"), "{failed}");
    assert_eq!(seen.lock().unwrap().as_slice(), ["dedicated"]);
    assert_eq!(crate::spend_guardrails::report(&store).unwrap().utc.calls, 0);
}

#[tokio::test]
async fn the_receipt_and_trace_follow_the_provider_that_finished_the_turn() {
    let dir = tempfile::tempdir().unwrap();
    let provider = "http:initial.invalid";
    let app = Router::new().route("/v1/chat/completions", post(|Json(request): Json<Value>| async move {
        let last = request["messages"].as_array().unwrap().last().unwrap();
        let reply = if last["role"] == "tool" {
            Message::assistant("from fallback")
        } else {
            ScriptedLlm::tool_call("task_list", json!({}))
        };
        Json(json!({"model": "local-ok", "choices": [{"index": 0, "message": reply, "finish_reason": "stop"}]}))
    }));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base_url = format!("http://{}/v1", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, app).await.unwrap() });
    let (mut agent, _) = agent_with(ScriptedLlm::new(vec![]), Mode::Ask, Arc::new(DenyAll), dir.path());
    agent.cfg.ensure_home().unwrap();
    let target = FallbackTarget { provider: "http".into(), model: "local-ok".into(), base_url };
    save_config(&agent.store, FailoverConfig { enabled: true, chain: vec![target], ..Default::default() }).unwrap();
    let primary = BusyThenOk { hits: AtomicUsize::new(0), identity: provider.into() };
    agent.llm = Arc::new(live_client(&agent.store, &agent.cfg, Arc::new(primary)));
    let mut session = Session::create(&agent.store, "routing").unwrap();
    let reply = agent.run_turn(&mut session, "hello", &null_sink()).await.unwrap();
    assert_eq!(reply, "from fallback");
    assert_eq!(session.messages.last().unwrap().text(), reply);
    let summaries = crate::trace::list(&agent.store).unwrap();
    let trace = crate::trace::get(&agent.store, summaries[0]["id"].as_str().unwrap()).unwrap().unwrap();
    let steps: Vec<_> = trace.steps.iter().filter(|s| s.kind == "llm_response").collect();
    assert_eq!(steps.len(), 2);
    let receipts: Vec<(String, String)> = agent.store.with_conn(|db| {
        let mut stmt = db.prepare("SELECT provider, model FROM spend_events ORDER BY id")?;
        let rows = stmt.query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?;
        Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
    }).unwrap();
    assert_eq!(receipts, vec![("http:127.0.0.1".to_string(), "local-ok".to_string()); 2]);
    for step in steps {
        assert_eq!(step.input.as_ref().unwrap()["provider"], provider);
        assert_eq!(step.provider.as_deref(), Some("http:127.0.0.1"));
        assert_eq!(step.model.as_deref(), Some("local-ok"));
        let span = trace.spans.iter().find(|s| Some(&s.id) == step.span_id.as_ref()).unwrap();
        assert_eq!(span.provider, step.provider);
        assert_eq!(span.model, step.model);
    }
    assert_eq!(agent.llm.audit_identity().0, provider);
}

#[tokio::test]
async fn overlapping_turns_keep_their_own_answering_provider() {
    use crate::llm::standby;

    let dir = tempfile::tempdir().unwrap();
    let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let fallback = FallbackTarget { provider: "http".into(), model: "local-ok".into(), base_url: local_ok().await };
    save_config(&store, FailoverConfig { enabled: true, chain: vec![fallback], ..Default::default() }).unwrap();
    let identity = format!("http:overlap-{}", uuid::Uuid::new_v4().simple());
    let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity: identity.clone() });
    let llm = live_client(&store, &cfg, primary);

    // Pause between the first reply and its audit while another turn uses the same client.
    let (answered, wait_for_answer) = tokio::sync::oneshot::channel();
    let (resume, wait_for_other) = tokio::sync::oneshot::channel();
    let first = standby::turn(async {
        let reply = llm.chat(req(), &|_| {}).await.unwrap();
        assert_eq!(reply.message.text(), "from fallback");
        answered.send(()).unwrap();
        wait_for_other.await.unwrap();
        assert_eq!(llm.audit_identity().0, "http:127.0.0.1", "the first turn still credits its fallback");

        let err = standby::as_chosen(llm.chat(req(), &|_| {})).await.unwrap_err();
        assert!(err.to_string().contains("429"));
        assert_eq!(llm.audit_identity().0, identity, "a later call in the same turn starts fresh");
    });
    let other = standby::turn(async {
        wait_for_answer.await.unwrap();
        let err = standby::as_chosen(llm.chat(req(), &|_| {})).await.unwrap_err();
        assert!(err.to_string().contains("429"));
        assert_eq!(llm.audit_identity().0, identity, "the pinned call stays with the primary");
        resume.send(()).unwrap();
    });
    tokio::join!(first, other);
    assert_eq!(llm.audit_identity().0, identity);
}

#[tokio::test]
async fn the_answer_survives_a_change_of_model_before_the_audit() {
    let dir = tempfile::tempdir().unwrap();
    let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let (_, original) = hop("original", None);
    let (_, replacement) = hop("replacement", None);
    let llm = live_client(&store, &cfg, original);
    crate::llm::standby::turn(async {
        let answer = llm.chat(req(), &|_| {}).await.unwrap();
        assert_eq!(answer.message.text(), "original");
        llm.swap(replacement);
        assert_eq!(llm.requested_provider(), "replacement");
        assert_eq!(llm.audit_identity().0, "original");
        assert!(crate::llm::standby::acting().is_none());
        assert_eq!(llm.chat(req(), &|_| {}).await.unwrap().message.text(), "replacement");
        assert_eq!(llm.audit_identity().0, "replacement");
    }).await;
    assert_eq!(llm.audit_identity().0, "replacement");
}

struct PaidBackup {
    _dir: tempfile::TempDir,
    store: Store,
    settings: crate::llm::LiveSettings,
    llm: crate::llm::SwappableLlm,
    primary: Arc<BusyThenOk>,
    backup: Arc<RemoteHop>,
    url: String,
}

impl PaidBackup {
    fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        let store = Store::in_memory().unwrap();
        crate::risk_notice::accept_current(&store).unwrap();
        let prices = json!({"day": 10, "prices": {"remote-ollama": {"input": 1, "output": 2}}});
        crate::spending::change(&store, serde_json::from_value(prices).unwrap()).unwrap();
        let id = uuid::Uuid::new_v4().simple().to_string();
        let url = format!("https://backup-{id}.invalid/v1");
        let target = FallbackTarget { provider: format!("fixture-{id}"), model: "remote-ollama".into(), base_url: url.clone() };
        save_config(&store, FailoverConfig { enabled: true, chain: vec![target], ..Default::default() }).unwrap();
        let backup = Arc::new(RemoteHop { hits: AtomicUsize::new(0), identity: format!("http:backup-{id}.invalid"), cli_version: String::new() });
        test_hops::set(&url, backup.clone());
        let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity: format!("http:primary-{id}.invalid") });
        let llm = crate::llm::SwappableLlm::new(primary.clone());
        let settings = Arc::new(std::sync::RwLock::new(Arc::new(cfg)));
        llm.meter(store.clone());
        llm.stand_by(settings.clone());
        Self { _dir: dir, store, settings, llm, primary, backup, url }
    }

    fn configure(&self, switch_accounts: bool, on_limit: crate::config::OnLimit) {
        let mut settings = self.settings.write().unwrap();
        let cfg = Arc::make_mut(&mut *settings);
        cfg.llm.switch_accounts = switch_accounts;
        cfg.inherit.enabled = true;
        cfg.inherit.on_limit = on_limit;
    }

    fn check_bills(&self, calls: usize) {
        assert_eq!(self.backup.hits.load(Ordering::SeqCst), calls);
        let cfg = self.settings.read().unwrap().clone();
        let report = crate::spending::report(&self.store, &cfg).unwrap();
        assert_eq!((report.today, report.unpriced_calls), (3.0 * calls as f64, 0));
    }
}

impl Drop for PaidBackup {
    fn drop(&mut self) {
        test_hops::clear(&self.url);
    }
}

struct PaidLoopback {
    transport: Arc<dyn Llm>,
    identity: String,
}

#[async_trait]
impl Llm for PaidLoopback {
    fn audit_identity(&self) -> (String, String) {
        (self.identity.clone(), String::new())
    }
    fn billed_model(&self) -> Option<&str> {
        Some("remote-ollama")
    }
    async fn chat(&self, request: ChatRequest, delta: DeltaFn<'_>) -> Result<ChatResponse> {
        self.transport.chat(request, delta).await
    }
}

#[derive(Clone, Copy)]
enum RetryPath {
    NextModel,
    SameModel,
    SameModelOnBackup,
}

async fn model_retry(f: &PaidBackup, provider: &str, path: RetryPath, request: ChatRequest) -> (Result<ChatResponse>, Vec<String>) {
    use axum::http::StatusCode;

    f.configure(true, crate::config::OnLimit::Auto);
    let mut cfg = (**f.settings.read().unwrap()).clone();
    cfg.enroll_test_vault();
    cfg.llm.account = "offline-fixture".into();
    cfg.llm.provider = provider.into();
    cfg.llm.model = "remote-ollama".into();
    let same = !matches!(path, RetryPath::NextModel);
    cfg.llm.max_retries = u32::from(same);
    cfg.llm.fallback_models = if same { vec![] } else { vec!["retry-timeout".into()] };

    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    cfg.llm.base_url = format!("http://{}/v1", listener.local_addr().unwrap());
    let requests = Arc::new(Mutex::new(Vec::new()));
    let seen = requests.clone();
    let store = f.store.clone();
    let anthropic = provider == "anthropic";
    let endpoint = if anthropic { "/v1/messages" } else { "/v1/chat/completions" };
    let app = Router::new().route(endpoint, post(move |Json(body): Json<Value>| {
        let mut seen = seen.lock().unwrap();
        seen.push(body["model"].as_str().unwrap().to_string());
        let first = seen.len() == 1;
        let store = store.clone();
        async move {
            if first {
                if same {
                    crate::spending::change(&store, serde_json::from_value(json!({"day": 0})).unwrap()).unwrap();
                    return (StatusCode::TOO_MANY_REQUESTS, Json(json!({})));
                }
                return (StatusCode::NOT_FOUND, Json(json!({})));
            }
            let reply = if anthropic {
                json!({"type":"message", "model":"provider-snapshot", "content":[{"type":"text","text":"ok"}],
                       "usage":{"input_tokens":1_000_000,"output_tokens":1_000_000}})
            } else {
                json!({"choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],
                       "usage":{"prompt_tokens":1_000_000,"completion_tokens":1_000_000}})
            };
            (StatusCode::OK, Json(reply))
        }
    }));
    let server = tokio::spawn(async move { axum::serve(listener, app).await });
    let transport: Arc<dyn Llm> = if anthropic {
        Arc::new(crate::llm::AnthropicLlm::from_config(&cfg).unwrap())
    } else {
        Arc::new(crate::llm::HttpLlm::from_config(&cfg).unwrap())
    };
    let identity = format!("{provider}:retry-{}.invalid", uuid::Uuid::new_v4().simple());
    let client = Arc::new(PaidLoopback { transport, identity });
    if matches!(path, RetryPath::SameModelOnBackup) {
        test_hops::set(&f.url, client);
    } else {
        f.llm.swap(client);
    }
    let result = f.llm.chat(request, &|_| {}).await;
    server.abort();
    let sent = requests.lock().unwrap().clone();
    (result, sent)
}

#[tokio::test]
async fn model_retry_stops_before_an_unpriced_request_without_changing_provider() {
    for provider in ["http", "anthropic"] {
        let f = PaidBackup::new();
        let (reply, sent) = model_retry(&f, provider, RetryPath::NextModel, req()).await;
        let error = reply.unwrap_err();
        assert!(crate::spending::is_stop(&error), "{provider}: {error}");
        assert!(error.to_string().contains("retry-timeout"), "{error}");
        assert_eq!(sent, ["remote-ollama"]);
        assert_eq!(f.backup.hits.load(Ordering::SeqCst), 0);
        assert_eq!(f.store.spending_total("").unwrap(), (0.0, 0));
        assert_eq!(crate::spend_guardrails::report(&f.store).unwrap().utc.calls, 0);
    }
}

#[tokio::test]
async fn model_retry_prices_the_accepted_request_even_under_a_server_alias() {
    for provider in ["http", "anthropic"] {
        let f = PaidBackup::new();
        let prices = json!({"prices":{"retry-timeout":{"input":3,"output":5}}});
        crate::spending::change(&f.store, serde_json::from_value(prices).unwrap()).unwrap();
        let requested = ChatRequest { model: Some("remote-ollama".into()), ..req() };
        let (reply, sent) = model_retry(&f, provider, RetryPath::NextModel, requested).await;
        let reply = reply.unwrap();
        assert_eq!(sent, ["remote-ollama", "retry-timeout"]);
        assert_eq!(reply.model, if provider == "anthropic" { "provider-snapshot" } else { "retry-timeout" });
        assert_eq!(f.store.spending_total("").unwrap(), (8.0, 0));
        let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
        assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 2_000_000, 0, 8.0));
        let row: (String, String) = f.store.with_conn(|db| Ok(db.query_row(
            "SELECT provider, model FROM spend_events", [], |r| Ok((r.get(0)?, r.get(1)?))
        )?)).unwrap();
        assert_eq!(row, (f.llm.requested_provider(), reply.model));
    }
}

#[tokio::test]
async fn model_retry_without_a_cap_counts_unknown_cost_instead_of_pricing_the_first_model() {
    for provider in ["http", "anthropic"] {
        let f = PaidBackup::new();
        crate::spending::change(&f.store, serde_json::from_value(json!({"day":null})).unwrap()).unwrap();
        let (reply, sent) = model_retry(&f, provider, RetryPath::NextModel, req()).await;
        assert_eq!(reply.unwrap().message.text(), "ok");
        assert_eq!(sent, ["remote-ollama", "retry-timeout"]);
        assert_eq!(f.store.spending_total("").unwrap(), (0.0, 1));
        let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
        assert_eq!((day.calls, day.unpriced_calls, day.usd), (1, 1, 0.0));
    }
}

#[tokio::test]
async fn model_retry_rechecks_a_changed_limit_on_primary_and_backup() {
    for provider in ["http", "anthropic"] {
        for path in [RetryPath::SameModel, RetryPath::SameModelOnBackup] {
            let f = PaidBackup::new();
            let (reply, sent) = model_retry(&f, provider, path, req()).await;
            let error = reply.unwrap_err();
            assert!(crate::spending::is_stop(&error), "{provider}: {error}");
            assert_eq!(sent, ["remote-ollama"]);
            assert_eq!(f.store.spending_total("").unwrap(), (0.0, 0));
            assert_eq!(crate::spend_guardrails::report(&f.store).unwrap().utc.calls, 0);
        }
    }
}

#[tokio::test]
async fn a_paid_fallback_shares_the_charge_with_daily_caps_unless_overridden() {
    use crate::spend_guardrails::{self, TokenPrice};
    for (rate, cap_usd) in [(None, 3.0), (Some(0.0), 0.0), (Some(4.0), 6.0)] {
        let f = PaidBackup::new();
        f.configure(true, crate::config::OnLimit::Auto);
        if let Some(input) = rate {
            let output = if input == 0.0 { 0.0 } else { 2.0 };
            spend_guardrails::save_price(&f.store, "remote-ollama", Some(TokenPrice { input, output })).unwrap();
        }
        f.llm.chat(req(), &|_| {}).await.unwrap();
        f.check_bills(1);
        let day = spend_guardrails::report(&f.store).unwrap().utc;
        assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 2_000_000, 0, cap_usd));
    }
}

#[tokio::test]
async fn a_primary_reply_keeps_cache_prices_in_both_spending_reports() {
    struct Cached;
    #[async_trait]
    impl Llm for Cached {
        fn audit_identity(&self) -> (String, String) {
            ("anthropic:provider.example".into(), String::new())
        }
        fn billed_model(&self) -> Option<&str> {
            Some("claude-opus-5-6")
        }
        async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
            Ok(ChatResponse {
                message: Message::assistant("hello"),
                model: "claude-opus-5-6".into(),
                usage: Usage { prompt_tokens: 103_000, completion_tokens: 500, cache_creation_tokens: 2_000, cache_read_tokens: 100_000 },
            })
        }
    }
    let f = PaidBackup::new();
    f.llm.swap(Arc::new(Cached));
    f.llm.chat(ChatRequest { model: Some("claude-opus-5-6".into()), ..req() }, &|_| {}).await.unwrap();
    let cfg = f.settings.read().unwrap().clone();
    let usage = crate::spending::report(&f.store, &cfg).unwrap();
    let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
    assert_eq!((usage.today, usage.unpriced_calls), (0.044, 0));
    assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 103_500, 0, 0.044));
}

#[tokio::test]
async fn backup_policy_opt_out_and_ask_return_the_original_limit() {
    use crate::config::OnLimit;

    for (switch, on_limit) in [(false, OnLimit::Auto), (true, OnLimit::Ask)] {
        let f = PaidBackup::new();
        f.configure(switch, on_limit);
        let error = f.llm.chat(req(), &|_| {}).await.unwrap_err();
        assert!(error.to_string().contains("429"));
        assert_eq!(f.primary.hits.load(Ordering::SeqCst), 1);
        assert!(recent_events(&f.store, 10).unwrap().is_empty());
        f.check_bills(0);
    }
}

#[tokio::test]
async fn backup_policy_allow_does_not_grant_later_turns_permission() {
    use crate::config::OnLimit;
    use crate::llm::standby;

    let f = PaidBackup::new();
    f.configure(true, OnLimit::Auto);
    let reply = f.llm.chat(req(), &|_| {}).await.unwrap();
    assert_eq!(reply.model, "remote-ollama");
    assert_eq!(f.primary.hits.load(Ordering::SeqCst), 1);
    f.check_bills(1);
    for (switch, on_limit, own_limits) in [(false, OnLimit::Auto, false), (true, OnLimit::Ask, false), (true, OnLimit::Auto, true)] {
        f.configure(switch, on_limit);
        let rule = standby::Rule { attended: true, own_limits };
        let error = standby::run(rule, f.llm.chat(req(), &|_| {})).await.unwrap_err();
        assert!(error.to_string().contains("429"));
        f.check_bills(1);
    }
    assert_eq!(f.primary.hits.load(Ordering::SeqCst), 4);
    assert_eq!(recent_events(&f.store, 10).unwrap().len(), 1);
}

#[tokio::test]
async fn subscription_replies_keep_tokens_and_ignore_dollar_prices_on_both_paths() {
    for fallback in [false, true] {
        let f = PaidBackup::new();
        f.configure(true, crate::config::OnLimit::Auto);
        let zero = serde_json::from_value(json!({ "day": 0 })).unwrap();
        crate::spending::change(&f.store, zero).unwrap();
        let rate = crate::spend_guardrails::TokenPrice { input: 1.0, output: 2.0 };
        crate::spend_guardrails::save_price(&f.store, "remote-ollama", Some(rate)).unwrap();
        let cli = Arc::new(RemoteHop {
            hits: AtomicUsize::new(0),
            identity: "codex-cli".into(),
            cli_version: "fixture".into(),
        });
        if fallback {
            test_hops::set(&f.url, cli.clone());
        } else {
            f.llm.swap(cli.clone());
        }
        let request = if fallback { req() } else { ChatRequest { model: Some("remote-ollama".into()), ..req() } };
        let reply = f.llm.chat(request, &|_| {}).await.unwrap();
        assert_eq!(reply.model, "remote-ollama");
        assert_eq!(cli.hits.load(Ordering::SeqCst), 1);
        let cfg = f.settings.read().unwrap().clone();
        let billed = crate::spending::report(&f.store, &cfg).unwrap();
        let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
        assert_eq!((billed.today, billed.unpriced_calls), (0.0, 0));
        assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 2_000_000, 0, 0.0));
    }
}

#[tokio::test]
async fn backup_policy_overlapping_turns_make_independent_choices() {
    use crate::llm::standby;

    let f = PaidBackup::new();
    f.configure(true, crate::config::OnLimit::Auto);
    let primary = Arc::new(SplitPrimary {
        barrier: Arc::new(tokio::sync::Barrier::new(2)),
        identity: f.primary.identity.clone(),
        hits: AtomicUsize::new(0),
    });
    f.llm.swap(primary.clone());
    let turn = |own_limits| standby::run(standby::Rule { attended: true, own_limits }, async {
        let request = ChatRequest { messages: vec![Message::user("please failover")], ..Default::default() };
        let result = f.llm.chat(request, &|_| {}).await;
        (result, f.llm.audit_identity())
    });
    let ((held, first), (allowed, second)) = tokio::join!(turn(true), turn(false));
    assert!(held.unwrap_err().to_string().contains("429"));
    assert_eq!(first, primary.audit_identity());
    assert_eq!(allowed.unwrap().model, "remote-ollama");
    assert_eq!(second, f.backup.audit_identity());
    assert_eq!(primary.hits.load(Ordering::SeqCst), 2);
    f.check_bills(1);
}

#[tokio::test]
async fn backup_policy_ask_still_allows_a_service_outage() {
    let f = PaidBackup::new();
    let (_, outage) = hop("outage-with-ask", Some("503 Service Unavailable"));
    f.llm.swap(outage.clone());
    f.configure(false, crate::config::OnLimit::Auto);
    let error = f.llm.chat(req(), &|_| {}).await.unwrap_err();
    assert!(error.to_string().contains("503"));
    f.check_bills(0);
    f.configure(true, crate::config::OnLimit::Ask);
    assert_eq!(f.llm.chat(req(), &|_| {}).await.unwrap().model, "remote-ollama");
    assert_eq!(outage.hits.load(Ordering::SeqCst), 2);
    f.check_bills(1);
}

#[tokio::test]
async fn backup_policy_ask_stops_at_a_later_usage_limit() {
    let f = PaidBackup::new();
    f.configure(true, crate::config::OnLimit::Ask);
    let (_, outage) = hop("outage-before-limit", Some("503 Service Unavailable"));
    f.llm.swap(outage);
    let url = format!("{}/limited", f.url);
    let mut chain = config(&f.store).unwrap();
    chain.chain.insert(0, FallbackTarget { provider: f.primary.identity.clone(), model: "remote-ollama".into(), base_url: url.clone() });
    save_config(&f.store, chain).unwrap();
    test_hops::set(&url, f.primary.clone());
    let result = f.llm.chat(req(), &|_| {}).await;
    test_hops::clear(&url);
    assert!(result.unwrap_err().to_string().contains("429"));
    assert_eq!(f.primary.hits.load(Ordering::SeqCst), 1);
    f.check_bills(0);
}

#[test]
fn spending_offers_one_price_per_model_the_router_can_choose() {
    let store = Store::in_memory().unwrap();
    let mut cfg = crate::config::Config::default();
    cfg.llm.provider = "http".into();
    cfg.llm.base_url = "https://models.example/v1".into();
    cfg.llm.model = "gpt-4o-mini".into();
    cfg.llm.fast_model = "owner-fast".into();
    cfg.llm.deep_model = "owner-deep".into();
    cfg.llm.fallback_models = vec!["owner-other".into(), "owner-fast".into()];
    crate::spending::change(&store, serde_json::from_value(json!({"day": 2})).unwrap()).unwrap();
    assert!(crate::spending::before(&store, "owner-fast").is_err());
    assert_eq!(crate::spending::report(&store, &cfg).unwrap().unpriced, ["owner-fast", "owner-deep", "owner-other"]);
    let prices = json!({"prices": {"owner-fast": {"input": 1, "output": 2}}});
    crate::spending::change(&store, serde_json::from_value(prices).unwrap()).unwrap();
    assert!(crate::spending::before(&store, "owner-fast").is_ok());
    assert_eq!(crate::spending::report(&store, &cfg).unwrap().unpriced, ["owner-deep", "owner-other"]);
    cfg.llm.base_url = "http://localhost:8080/v1".into();
    assert!(crate::spending::report(&store, &cfg).unwrap().unpriced.is_empty());
    cfg.llm.provider = "codex-cli".into();
    cfg.llm.base_url.clear();
    assert!(crate::spending::report(&store, &cfg).unwrap().unpriced.is_empty());
}

#[test]
fn changing_to_a_cli_leaves_the_http_account_and_its_overrides_behind() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let store = Store::in_memory().unwrap();
    cfg.llm.provider = "http".into();
    cfg.llm.base_url = "https://primary.example/v1".into();
    cfg.llm.account = "web-account".into();
    cfg.llm.cli_command = "other".into();
    cfg.llm.cli_args = vec!["old-argument".into()];
    cfg.llm.cli_config_dir = "other-login".into();
    let target = FallbackTarget { provider: "codex-cli".into(), model: "chosen".into(), base_url: String::new() };
    let bound = bind_hop(&store, &cfg, &target).unwrap();
    assert!(bound.llm.account.is_empty());
    assert!(bound.llm.base_url.is_empty());
    assert!(bound.llm.api_key_env.is_empty());
    assert!(bound.llm.cli_command.is_empty());
    assert!(bound.llm.cli_args.is_empty());
    assert!(bound.llm.cli_config_dir.is_empty());
    assert_eq!(bound.llm.cli_model, "chosen");
    assert_eq!(bound.llm.other_config_dirs, ["other-login"]);
    assert_eq!(cfg.llm.account, "web-account");
    assert_eq!(cfg.llm.cli_config_dir, "other-login");
    cfg.llm.provider = target.provider.clone();
    cfg.llm.account = "own-account".into();
    let same = bind_hop(&store, &cfg, &target).unwrap();
    assert_eq!(same.llm.account, "own-account");
    assert_eq!(same.llm.cli_config_dir, "other-login");
    assert_eq!(same.llm.cli_command, "other");
    assert_eq!(same.llm.cli_args, ["old-argument"]);
    let mixed = FallbackTarget { base_url: "https://web.example/v1".into(), ..target };
    assert!(bind_hop(&store, &cfg, &mixed).is_err());
    let unknown = FallbackTarget { provider: "unrecognized".into(), ..mixed };
    assert!(bind_hop(&store, &cfg, &unknown).is_err());
}

#[tokio::test]
async fn fallback_selection_keeps_attendance_and_local_only_rules_separate() {
    use crate::llm::standby::{run, Rule};

    let store = Store::in_memory().unwrap();
    let mut cfg = crate::config::Config::default();
    cfg.llm.base_url = "https://models.example/v1".into();
    let target = |provider: &str| FallbackTarget { provider: provider.into(), model: "chosen".into(), base_url: String::new() };
    let chain = vec![target("codex-cli"), target("openai"), target("mlx")];
    save_config(&store, FailoverConfig { enabled: true, chain, ..Default::default() }).unwrap();
    let selected = |cfg: &crate::config::Config| eligible_chain(&store, cfg).unwrap().chain;
    assert_eq!(selected(&cfg), [target("openai"), target("mlx")]);
    let attended = Rule { attended: true, ..Default::default() };
    run(attended, async {
        assert_eq!(selected(&cfg), [target("codex-cli"), target("openai"), target("mlx")]);
    }).await;
    cfg.llm.allow_unattended_subscription = true;
    assert_eq!(selected(&cfg), [target("codex-cli"), target("openai"), target("mlx")]);
    cfg.llm.base_url = "http://127.0.0.1:8090/v1".into();
    assert_eq!(selected(&cfg), [target("mlx")]);
}

#[test]
fn spending_offers_a_price_for_each_active_paid_fallback_only_once() {
    let store = Store::in_memory().unwrap();
    let mut cfg = crate::config::Config::default();
    cfg.llm.provider = "http".into();
    cfg.llm.base_url = "https://primary.example/v1".into();
    cfg.llm.model = "gpt-4o-mini".into();
    let target = |provider: &str, model: &str, base_url: &str| FallbackTarget {
        provider: provider.into(), model: model.into(), base_url: base_url.into(),
    };
    let mut chain = FailoverConfig {
        enabled: true,
        chain: vec![
            target("ollama", "remote-special", "https://backup.example/v1"),
            target("http", "remote-special", "https://another.example/v1"),
            target("http", "gpt-4o-mini", ""),
            target("http", "loopback", "http://127.0.0.1:9200/v1"),
            target("mlx", "on-device", ""),
            target("codex-cli", "subscription", ""),
        ],
        ..Default::default()
    };
    let limits = serde_json::from_value(json!({ "day": 2 })).unwrap();
    crate::spending::change(&store, limits).unwrap();
    save_config(&store, chain.clone()).unwrap();
    assert!(crate::spending::before(&store, "remote-special").is_err());
    assert_eq!(crate::spending::report(&store, &cfg).unwrap().unpriced, ["remote-special"]);
    chain.enabled = false;
    save_config(&store, chain.clone()).unwrap();
    assert!(crate::spending::report(&store, &cfg).unwrap().unpriced.is_empty());
    chain.enabled = true;
    save_config(&store, chain).unwrap();
    let prices = json!({ "prices": { "remote-special": { "input": 1, "output": 2 } } });
    crate::spending::change(&store, serde_json::from_value(prices).unwrap()).unwrap();
    assert!(crate::spending::before(&store, "remote-special").is_ok());
    assert!(crate::spending::report(&store, &cfg).unwrap().unpriced.is_empty());
}

#[tokio::test]
async fn backup_scope_local_requests_skip_paid_hosts_even_during_cooldown() {
    let f = PaidBackup::new();
    f.configure(true, crate::config::OnLimit::Auto);
    let id = uuid::Uuid::new_v4().simple().to_string();
    let home = format!("studio-{id}.local");
    {
        let mut settings = f.settings.write().unwrap();
        Arc::make_mut(&mut *settings).llm.base_url = format!("http://{home}:11434/v1");
    }
    let primary = Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity: format!("http:{home}") });
    f.llm.swap(primary.clone());
    let error = f.llm.chat(req(), &|_| {}).await.unwrap_err();
    assert!(error.to_string().contains("429"));
    f.check_bills(0);

    let url = format!("http://127.0.0.1:11434/fixture-{id}");
    let local = Arc::new(RemoteHop { hits: AtomicUsize::new(0), identity: "http:127.0.0.1".into(), cli_version: String::new() });
    let mut chain = config(&f.store).unwrap();
    chain.chain.push(FallbackTarget { provider: format!("local-{id}"), model: "remote-ollama".into(), base_url: url.clone() });
    chain.max_attempts = 1;
    save_config(&f.store, chain).unwrap();
    test_hops::set(&url, local.clone());
    let first = f.llm.chat(req(), &|_| {}).await;
    let again = f.llm.chat(req(), &|_| {}).await;
    test_hops::clear(&url);
    first.unwrap();
    again.unwrap();
    assert_eq!(primary.hits.load(Ordering::SeqCst), 2);
    assert_eq!(local.hits.load(Ordering::SeqCst), 2);
    f.check_bills(0);
}

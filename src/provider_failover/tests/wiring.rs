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
    assert!(failed.to_string().contains("429"), "{failed}");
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
async fn each_switch_names_the_provider_that_failed_and_why() {
    let dir = tempfile::tempdir().unwrap();
    let cfg = crate::config::Config { home: dir.path().join("home"), ..Default::default() };
    cfg.ensure_home().unwrap();
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let id = uuid::Uuid::new_v4().simple().to_string();
    let target = |name: &str| FallbackTarget { provider: format!("{name}-{id}"), model: "x".into(), base_url: format!("https://{id}.example/{name}") };
    let (second, third) = (target("second"), target("third"));
    let down = hop("demo", Some("[m] 503 Service Unavailable from https://api.example: down"));
    let up = hop("demo", None);
    test_hops::set(&second.base_url, down);
    test_hops::set(&third.base_url, up);
    save_config(&store, FailoverConfig { enabled: true, chain: vec![second.clone(), third.clone()], ..Default::default() }).unwrap();
    let primary = format!("http:first-{id}");
    let llm = live_client(&store, &cfg, Arc::new(BusyThenOk { hits: AtomicUsize::new(0), identity: primary.clone() }));
    llm.chat(req(), &|_| {}).await.unwrap();
    test_hops::clear(&second.base_url);
    test_hops::clear(&third.base_url);
    let mut events: Vec<_> = recent_events(&store, 10).unwrap().into_iter().map(|e| (e.from_provider, e.to_provider, e.reason_code)).collect();
    events.sort_by_key(|e| e.0 != canonical_provider(&primary));
    let [a, b, c] = [&primary, &second.provider, &third.provider].map(|p| canonical_provider(p));
    assert_eq!(events, [(a, b.clone(), "http_429".to_string()), (b, c, "http_503".to_string())]);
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
    let original = hop("original", None);
    let replacement = hop("replacement", None);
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
async fn a_local_job_stops_before_an_external_primary_backup_and_embedding() {
    use crate::model_policy::{Blocked, ModelPolicy};
    let f = PaidBackup::new();
    let cfg = f.settings.read().unwrap().clone();
    let chain = config(&f.store).unwrap();
    ModelPolicy::LocalOnly.scope(async {
        let stopped = f.llm.chat(req(), &|_| {}).await.unwrap_err();
        assert!(stopped.is::<Blocked>());
        assert!(f.llm.embed(&["text".into()]).await.unwrap_err().is::<Blocked>());
        let attempt = run_chain(&f.store, &cfg, "http:localhost", req(), &|_| {}, "http_429", &chain).await;
        assert!(attempt.unwrap_err().is::<Blocked>());
    }).await;
    assert_eq!(f.primary.hits.load(Ordering::SeqCst), 0);
    f.check_bills(0);
}

#[tokio::test]
async fn concurrent_jobs_do_not_share_or_downgrade_destination_constraints() {
    use crate::model_policy::{check, ModelPolicy};
    let restricted = ModelPolicy::LocalOnly.scope(async {
        tokio::task::yield_now().await;
        for host in ["http:127.0.0.1", "anthropic:[::1]", "http:localhost."] {
            check(host).unwrap();
        }
        for host in ["http:localhost.invalid", "http:192.168.0.2", "claude-cli", "unknown"] {
            assert!(check(host).is_err());
        }
        ModelPolicy::Configured.scope(async { assert!(check("http:external.invalid").is_err()) }).await;
        ModelPolicy::ZeroRetention.scope(async { assert!(check("http:localhost").is_err()) }).await;
        check("http:localhost").unwrap();
    });
    let ordinary = async {
        tokio::task::yield_now().await;
        check("http:external.invalid").unwrap();
    };
    tokio::join!(restricted, ordinary);
    check("http:external.invalid").unwrap();
}

#[tokio::test]
async fn known_redirect_quotes_and_charges_only_the_documented_host() {
    let f = PaidBackup::new();
    let mut cfg = (**f.settings.read().unwrap()).clone();
    cfg.llm.provider = "http".into();
    cfg.llm.account = "fixture".into();
    cfg.llm.base_url = "https://generativelanguage.googleapis.com/v1beta/openai".into();
    cfg.llm.model = "gemini-4-argon".into();
    let preview = crate::spending::report(&f.store, &cfg).unwrap();
    let change = &preview.model_changes[0];
    assert_eq!(change.requested, "gemini-4-argon");
    assert_eq!(change.reported, None);
    assert_eq!(change.billable.as_deref(), Some("gemini-4-carbon"));
    assert_eq!((change.input_per_million, change.output_per_million, change.read_per_million), (Some(4.0), Some(20.0), Some(0.2)));
    assert!(preview.unpriced.is_empty());
    let provider = "http:generativelanguage.googleapis.com";
    crate::spending::routes::observe(&f.store, provider, &cfg.llm.model, &cfg.llm.model).unwrap();
    let observed = crate::spending::report(&f.store, &cfg).unwrap();
    assert_eq!(observed.model_changes[0].reported.as_deref(), Some("gemini-4-argon"));
    assert_eq!(observed.model_changes[0].billable.as_deref(), Some("gemini-4-carbon"));
    crate::spending::routes::before(&f.store, provider, &cfg.llm.model).unwrap();
    let reply = ChatResponse {
        message: Message::assistant("answer"),
        model: cfg.llm.model.clone(),
        usage: crate::llm::Usage { prompt_tokens: 1_000_000, completion_tokens: 10_000, cache_read_tokens: 200_000, ..Default::default() },
    };
    crate::spend_guardrails::note_reply(&f.store, provider, Some(&cfg.llm.model), &reply);
    assert_eq!(f.store.spending_total("").unwrap(), (3.44, 0));
    assert_eq!(crate::spend_guardrails::report(&f.store).unwrap().utc.usd, 3.44);
    cfg.llm.base_url = "https://models.invalid/v1".into();
    let other = crate::spending::report(&f.store, &cfg).unwrap();
    assert_eq!(other.unpriced, ["gemini-4-argon"]);
    assert!(other.model_changes.is_empty());
    assert!(crate::spending::routes::before(&f.store, "http:models.invalid", &cfg.llm.model).is_err());
}

#[test]
fn an_unrelated_namespace_cannot_claim_a_published_or_free_rate_after_routing() {
    let store = Store::in_memory().unwrap();
    for unexpected in ["example/gemini-4-carbon", "example/zero:FREE", "https://models.invalid/anything", "[unrecognized model]"] {
        let quote = crate::spending::routes::verified_price(&store, "gemini-4-carbon", unexpected).unwrap();
        assert!(quote.is_none());
    }
}

#[tokio::test]
async fn unrecognized_answer_blocks_the_next_capped_call_before_transport() {
    let f = PaidBackup::new();
    let mut cfg = (**f.settings.read().unwrap()).clone();
    cfg.enroll_test_vault();
    cfg.llm.account = "fixture".into();
    cfg.llm.provider = "http".into();
    cfg.llm.model = "gemini-4-carbon".into();
    cfg.llm.fallback_models.clear();
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    cfg.llm.base_url = format!("http://{}/v1", listener.local_addr().unwrap());
    let sent = Arc::new(AtomicUsize::new(0));
    let seen = sent.clone();
    let server = Router::new().route("/v1/chat/completions", post(move || {
        seen.fetch_add(1, Ordering::SeqCst);
        async {
            Json(json!({
                "model":"unlisted-snapshot",
                "choices":[{"message":{"content":"ok"},"finish_reason":"stop"}],
                "usage":{"prompt_tokens":100_000,"completion_tokens":20_000,"prompt_tokens_details":{"cached_tokens":30_000}}
            }))
        }
    }));
    let running = tokio::spawn(async move { axum::serve(listener, server).await });
    let transport = Arc::new(crate::llm::HttpLlm::from_config(&cfg).unwrap());
    f.llm.swap(Arc::new(PaidLoopback { transport, identity: "http:models.invalid".into() }));
    let request = ChatRequest { model: Some(cfg.llm.model.clone()), ..req() };
    let frame = crate::agent::RunFrame::new("turn:unfamiliar".into(), f._dir.path().into(), f.store.clone(), null_sink());
    let reply = crate::agent::in_run(frame, f.llm.chat(request.clone(), &|_| {})).await.unwrap();
    assert_eq!(reply.model, "unlisted-snapshot");
    let trace = crate::trace::get(&f.store, "turn:unfamiliar").unwrap().unwrap();
    let [attempt] = trace.model_attempts.as_slice() else { panic!("one attempt expected") };
    assert_eq!(attempt.status, "unpriced");
    assert_eq!(attempt.requested.as_deref(), Some("gemini-4-carbon"));
    assert_eq!(attempt.reported.as_deref(), Some("unlisted-snapshot"));
    assert_eq!((attempt.billable.as_deref(), attempt.estimate_micros), (None, None));
    assert_eq!(attempt.usage.as_ref().unwrap().cache_read_tokens, 30_000);
    assert_eq!(f.store.spending_total("").unwrap(), (0.0, 1));
    let stopped = f.llm.chat(request.clone(), &|_| {}).await.unwrap_err();
    assert!(crate::spending::is_stop(&stopped));
    assert_eq!(sent.load(Ordering::SeqCst), 1);
    cfg.llm.base_url = "https://models.invalid/v1".into();
    let warning = crate::spending::report(&f.store, &cfg).unwrap();
    assert_eq!(warning.unpriced, ["unlisted-snapshot"]);
    assert_eq!(warning.model_changes[0].reported.as_deref(), Some("unlisted-snapshot"));
    let prices = json!({"prices":{"unlisted-snapshot":{"input":3,"output":5}}});
    crate::spending::change(&f.store, serde_json::from_value(prices).unwrap()).unwrap();
    f.llm.chat(request, &|_| {}).await.unwrap();
    running.abort();
    assert_eq!(sent.load(Ordering::SeqCst), 2);
    assert_eq!(f.store.spending_total("").unwrap(), (0.4, 1));
}

async fn rejected_retry(provider: &str, mode: &str, cap: Option<f64>, backup: bool) {
    use axum::http::{header::CONTENT_TYPE, HeaderMap};

    let f = PaidBackup::new();
    f.configure(true, crate::config::OnLimit::Auto);
    let prices = json!({"day":cap,"prices":{"reported-first":{"input":1,"output":1},"retry-next":{"input":1,"output":1}}});
    crate::spending::change(&f.store, serde_json::from_value(prices).unwrap()).unwrap();
    let mut cfg = (**f.settings.read().unwrap()).clone();
    cfg.enroll_test_vault();
    cfg.llm.account = "offline-fixture".into();
    cfg.llm.api_key_env = "HERON_REJECTED_FIXTURE_UNUSED".into();
    cfg.llm.provider = provider.into();
    cfg.llm.model = "remote-ollama".into();
    cfg.llm.fallback_models = vec!["retry-next".into()];
    cfg.llm.max_retries = u32::from(mode == "empty");
    if mode == "last" { cfg.llm.fallback_models.clear(); }
    if mode == "write-failure" {
        f.store.execute_batch_for_test("CREATE TRIGGER reject_charge BEFORE INSERT ON spending BEGIN SELECT RAISE(ABORT, 'fixture'); END;");
    }
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    cfg.llm.base_url = format!("http://{}/v1", listener.local_addr().unwrap());
    assert!(cfg.api_key().is_none());
    let incomplete = mode == "partial";
    let final_count = (!incomplete).then_some(12);
    if incomplete {
        let rate = crate::spend_guardrails::TokenPrice { input: 1.0, output: 1.0 };
        crate::spend_guardrails::save_price(&f.store, "reported-first", Some(rate)).unwrap();
    }
    let (endpoint, mut frames, answer, transport): (_, _, _, Arc<dyn Llm>) = if provider == "anthropic" {
        ("/v1/messages", vec![
            json!({"type":"message_start","message":{"model":"reported-first","usage":{"input_tokens":7,"output_tokens":1}}}),
            json!({"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"private fixture"}}),
            json!({"type":"content_block_stop","index":0}),
            json!({"type":"message_delta","delta":{"stop_reason":"max_tokens"},"usage":{"output_tokens":final_count}}),
            json!({"type":"message_stop"}),
        ], json!({"type":"message","model":"retry-next","content":[{"type":"text","text":"ok"}],
                  "stop_reason":"end_turn","usage":{"input_tokens":2,"output_tokens":1}}),
            Arc::new(crate::llm::AnthropicLlm::from_config(&cfg).unwrap()))
    } else {
        ("/v1/chat/completions", vec![
            json!({"model":"reported-first","choices":[{"delta":{"reasoning_content":"private fixture"}}],
                   "usage":{"prompt_tokens":7,"completion_tokens":1}}),
            json!({"choices":[{"delta":{},"finish_reason":"length"}]}),
            json!({"choices":[],"usage":{"prompt_tokens":7,"completion_tokens":final_count}}),
        ], json!({"model":"retry-next","choices":[{"message":{"role":"assistant","content":"ok"},"finish_reason":"stop"}],
                  "usage":{"prompt_tokens":2,"completion_tokens":1}}),
            Arc::new(crate::llm::HttpLlm::from_config(&cfg).unwrap()))
    };
    if mode == "empty" {
        if provider == "anthropic" {
            frames.retain(|v| !v["type"].as_str().unwrap().starts_with("content_block"));
        } else {
            frames[0]["choices"][0]["delta"] = json!({});
        }
    }
    if mode == "late-error" {
        frames.push(json!({"type":"error","error":{"message":"stream interrupted after final counts"}}));
    }
    let stream = frames.into_iter().map(|v| format!("data: {v}\n\n")).collect::<String>();
    let sent = Arc::new(Mutex::new(Vec::new()));
    let seen = sent.clone();
    let app = Router::new().route(endpoint, post(move |headers: HeaderMap, Json(body): Json<Value>| {
        assert!(!headers.contains_key("authorization") && !headers.contains_key("x-api-key"));
        let mut requests = seen.lock().unwrap();
        requests.push(body["model"].as_str().unwrap().to_owned());
        let response = if requests.len() == 1 {
            ([(CONTENT_TYPE, "text/event-stream")], stream.clone())
        } else {
            ([(CONTENT_TYPE, "application/json")], answer.to_string())
        };
        async move { response }
    }));
    let server = tokio::spawn(async move { axum::serve(listener, app).await });
    let identity = format!("{provider}:rejected-{}.invalid", uuid::Uuid::new_v4().simple());
    let client = Arc::new(PaidLoopback { transport, identity: identity.clone() });
    if backup {
        test_hops::set(&f.url, client);
    } else {
        f.llm.swap(client);
    }
    let frame = crate::agent::RunFrame::new("turn:rejected".into(), f._dir.path().into(), f.store.clone(), null_sink());
    let shown = Mutex::new(String::new());
    let mut request = req();
    if mode == "last" { request.model = Some("remote-ollama".into()); }
    let reply = crate::agent::in_run(frame, f.llm.chat(request, &|text| shown.lock().unwrap().push_str(text))).await;
    server.abort();
    let stopped = matches!(mode, "last" | "write-failure") || cap.is_some_and(|limit| incomplete || limit <= 0.000019);
    let sent = sent.lock().unwrap().clone();
    let trace = crate::trace::get(&f.store, "turn:rejected").unwrap().unwrap();
    let attempts: Vec<_> = trace.model_attempts.iter().filter(|a| a.provider == identity).collect();
    assert!(!serde_json::to_string(&attempts).unwrap().contains("private fixture"));
    if stopped {
        assert_eq!(sent, ["remote-ollama"]);
        let error = reply.unwrap_err();
        assert_eq!(crate::spending::is_stop(&error), mode != "last");
        assert!(!error.to_string().contains("private fixture"));
        assert_eq!(shown.into_inner().unwrap(), "");
    } else {
        assert_eq!(sent, ["remote-ollama", "retry-next"]);
        assert_eq!(reply.unwrap().message.text(), "ok");
        assert_eq!(shown.into_inner().unwrap(), "ok");
    }
    assert_eq!(attempts.len(), sent.len());
    assert_eq!(attempts[0].requested.as_deref(), Some("remote-ollama"));
    assert_eq!(attempts[0].reported.as_deref(), Some("reported-first"));
    let first = attempts[0].usage.as_ref().unwrap();
    let output = if incomplete { 0 } else { 12 };
    assert_eq!((first.prompt_tokens, first.completion_tokens), (7, output));
    let status = if incomplete { "missing_usage" } else { "priced" };
    assert_eq!(attempts[0].status, status);
    assert_eq!(attempts[0].estimate_micros, (!incomplete).then_some(19));
    if mode == "write-failure" {
        assert_eq!(f.store.spending_total("").unwrap(), (0.0, 0));
        return;
    }
    let extra = if stopped { 0 } else { 3 };
    let subtotal = if incomplete { 0 } else { 19 };
    let expected = (subtotal + extra) as f64 / 1e6;
    let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
    assert_eq!(f.store.spending_total("").unwrap(), (expected, u64::from(incomplete)));
    assert_eq!((day.calls, day.tokens, day.unpriced_calls), (sent.len() as u64, 7 + output + extra, u64::from(incomplete)));
    assert!((day.usd - expected).abs() < 1e-12);
    let mut usage = f.store.usage_per_model("").unwrap();
    usage.sort();
    let mut totals = vec![("reported-first".to_owned(), 7, output, 1)];
    if !stopped { totals.push(("retry-next".to_owned(), 2, 1, 1)); }
    assert_eq!(usage, totals);
}

#[tokio::test]
async fn reasoning_only_charges_stop_the_next_model_at_the_hard_cap() {
    for provider in ["http", "anthropic"] {
        for backup in [false, true] {
            rejected_retry(provider, "thinking", Some(0.000019), backup).await;
            rejected_retry(provider, "late-error", Some(0.000019), backup).await;
        }
    }
}

#[tokio::test]
async fn rejected_attempts_and_following_answers_are_billed_once_each() {
    for provider in ["http", "anthropic"] {
        for backup in [false, true] {
            rejected_retry(provider, "thinking", Some(0.0001), backup).await;
        }
    }
}

#[tokio::test]
async fn incomplete_thinking_usage_stays_unknown_and_blocks_only_capped_retries() {
    for provider in ["http", "anthropic"] {
        rejected_retry(provider, "partial", Some(1.0), false).await;
        rejected_retry(provider, "partial", None, false).await;
    }
}

#[tokio::test]
async fn a_final_empty_attempt_preserves_errors_and_checks_billing_before_same_model_retry() {
    for provider in ["http", "anthropic"] {
        rejected_retry(provider, "last", Some(1.0), false).await;
        rejected_retry(provider, "write-failure", Some(1.0), false).await;
        rejected_retry(provider, "empty", Some(0.000019), false).await;
    }
}

#[tokio::test]
async fn a_retried_answer_has_separate_receipts_and_a_single_charge() {
    for provider in ["http", "anthropic"] {
        let f = PaidBackup::new();
        let prices = json!({"prices":{"retry-timeout":{"input":3,"output":5},"provider-snapshot":{"input":2,"output":3}}});
        crate::spending::change(&f.store, serde_json::from_value(prices).unwrap()).unwrap();
        let frame = crate::agent::RunFrame::new("turn:retry".into(), f._dir.path().into(), f.store.clone(), null_sink());
        let (reply, sent) = crate::agent::in_run(frame, model_retry(&f, provider, RetryPath::NextModel, req())).await;
        assert_eq!(reply.unwrap().message.text(), "ok");
        assert_eq!(sent, ["remote-ollama", "retry-timeout"]);
        let trace = crate::trace::get(&f.store, "turn:retry").unwrap().unwrap();
        let [first, last] = trace.model_attempts.as_slice() else { panic!("two receipts expected") };
        assert_eq!((first.status.as_str(), first.estimate_micros, first.usage.as_ref()), ("failed", None, None));
        assert_eq!(first.requested.as_deref(), Some("remote-ollama"));
        assert_eq!(last.requested.as_deref(), Some("retry-timeout"));
        let (expected, reported) = if provider == "anthropic" { (5, Some("provider-snapshot")) } else { (8, None) };
        assert_eq!(last.reported.as_deref(), reported);
        assert_eq!(last.estimate_micros, Some(expected * 1_000_000));
        assert_eq!(f.store.spending_total("").unwrap(), (expected as f64, 0));
        assert_eq!(crate::spend_guardrails::report(&f.store).unwrap().utc.calls, 1);
    }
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

#[derive(Clone, Copy)]
enum CounterReply {
    Message,
    Start,
    Trailer,
}

async fn check_reply_counts(provider: &str, backup: bool, input: Option<u64>, output: Option<u64>) {
    check_wire_counts(provider, backup, input, output, CounterReply::Message).await;
}

async fn check_wire_counts(provider: &str, backup: bool, input: Option<u64>, output: Option<u64>, kind: CounterReply) {
    let f = PaidBackup::new();
    f.configure(true, crate::config::OnLimit::Auto);
    let mut cfg = (**f.settings.read().unwrap()).clone();
    cfg.enroll_test_vault();
    cfg.llm.account = "offline-fixture".into();
    cfg.llm.provider = provider.into();
    cfg.llm.model = "remote-ollama".into();
    cfg.llm.max_retries = 0;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    cfg.llm.base_url = format!("http://{}/v1", listener.local_addr().unwrap());
    let text = "The full answer is here.";
    let (endpoint, mut reply, transport): (_, _, Arc<dyn Llm>) = if provider == "anthropic" {
        ("/v1/messages", json!({"type":"message", "content":[{"type":"text","text":text}], "stop_reason":"end_turn"}),
            Arc::new(crate::llm::AnthropicLlm::from_config(&cfg).unwrap()))
    } else {
        ("/v1/chat/completions", json!({"choices":[{"message":{"role":"assistant","content":text},"finish_reason":"stop"}]}),
            Arc::new(crate::llm::HttpLlm::from_config(&cfg).unwrap()))
    };
    reply["model"] = json!("remote-ollama");
    reply["usage"] = json!({});
    if let Some(n) = input {
        reply["usage"][if provider == "anthropic" { "input_tokens" } else { "prompt_tokens" }] = json!(n);
    }
    if let Some(n) = output {
        reply["usage"][if provider == "anthropic" { "output_tokens" } else { "completion_tokens" }] = json!(n);
    }
    let (content_type, body) = match kind {
        CounterReply::Message => ("application/json", reply.to_string()),
        CounterReply::Start | CounterReply::Trailer => {
            let begin = json!({"input_tokens":input, "output_tokens":0});
            let stop = if matches!(kind, CounterReply::Start) { json!({}) } else { json!({"output_tokens":output}) };
            let mut frames = if provider == "anthropic" {
                vec![
                    json!({"type":"message_start","message":{"model":"remote-ollama","usage":begin}}),
                    json!({"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}),
                    json!({"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":text}}),
                    json!({"type":"content_block_stop","index":0}),
                    json!({"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":stop}),
                    json!({"type":"message_stop"}),
                ]
            } else {
                vec![
                    json!({"model":"remote-ollama","choices":[{"delta":{"role":"assistant"}}],
                        "usage":{"prompt_tokens":input,"completion_tokens":0}}),
                    json!({"choices":[{"delta":{"content":text}}]}),
                    json!({"choices":[{"delta":{},"finish_reason":"stop"}]}),
                ]
            };
            if provider != "anthropic" && matches!(kind, CounterReply::Trailer) {
                frames.push(json!({"choices":[],"usage":{"completion_tokens":output}}));
            }
            ("text/event-stream", frames.into_iter().map(|value| format!("data: {value}\n\n")).collect::<String>())
        }
    };
    let app = Router::new().route(endpoint, post(move || async move {
        ([(axum::http::header::CONTENT_TYPE, content_type)], body)
    }));
    let server = tokio::spawn(async move { axum::serve(listener, app).await });
    let identity = format!("{provider}:counters-{}.invalid", uuid::Uuid::new_v4().simple());
    let client = Arc::new(PaidLoopback { transport, identity });
    if backup {
        test_hops::set(&f.url, client);
    } else {
        f.llm.swap(client);
    }
    let frame = crate::agent::RunFrame::new("turn:counter".into(), f._dir.path().into(), f.store.clone(), null_sink());
    let response = crate::agent::in_run(frame, f.llm.chat(req(), &|_| {})).await;
    server.abort();
    let response = response.unwrap();
    assert_eq!(response.message.text(), text);
    let sent = input.unwrap_or_else(|| req().estimated_prompt_tokens() as u64);
    let received = output.unwrap_or_else(|| crate::util::estimate_tokens(text) as u64);
    assert_eq!((response.usage.prompt_tokens, response.usage.completion_tokens), (sent, received),
        "{provider} backup={backup} input={input:?} output={output:?}");
    let price = (sent + 2 * received) as f64 / 1_000_000.0;
    assert_eq!(f.store.spending_total("").unwrap(), (price, 0));
    let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
    assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, sent + received, 0, price));
    let trace = crate::trace::get(&f.store, "turn:counter").unwrap().unwrap();
    let last = trace.model_attempts.last().unwrap();
    if input.is_none() || output.is_none() {
        assert_eq!((last.status.as_str(), last.estimate_micros), ("missing_usage", None));
    } else {
        assert!(last.usage.is_some());
        assert_eq!((last.status.as_str(), last.estimate_micros), ("priced", Some(sent + 2 * received)));
    }
    let observed = last.usage.as_ref().map(|u| (u.prompt_tokens, u.completion_tokens)).unwrap_or_default();
    assert_eq!(observed, (input.unwrap_or(0), output.unwrap_or(0)));
}

#[tokio::test]
async fn streaming_preserves_split_input_and_only_accepts_final_output_counts() {
    for provider in ["http", "anthropic"] {
        for backup in [false, true] {
            check_wire_counts(provider, backup, Some(0), None, CounterReply::Start).await;
            check_wire_counts(provider, backup, Some(101), None, CounterReply::Start).await;
            check_wire_counts(provider, backup, Some(101), Some(0), CounterReply::Trailer).await;
            check_wire_counts(provider, backup, Some(101), Some(13), CounterReply::Trailer).await;
        }
    }
}

#[tokio::test]
async fn a_paid_primary_estimates_only_the_missing_output_count() {
    for provider in ["http", "anthropic"] {
        check_reply_counts(provider, false, Some(100), None).await;
        check_reply_counts(provider, false, Some(0), None).await;
    }
}

#[tokio::test]
async fn a_paid_backup_estimates_only_the_missing_input_count() {
    for provider in ["http", "anthropic"] {
        check_reply_counts(provider, true, None, Some(13)).await;
        check_reply_counts(provider, true, None, Some(0)).await;
    }
}

#[tokio::test]
async fn an_explicit_zero_is_distinct_from_an_absent_counter() {
    for provider in ["http", "anthropic"] {
        for backup in [false, true] {
            check_reply_counts(provider, backup, Some(0), Some(0)).await;
            check_reply_counts(provider, backup, Some(12), Some(0)).await;
            check_reply_counts(provider, backup, None, None).await;
            check_reply_counts(provider, backup, Some(11), Some(17)).await;
        }
    }
}

#[tokio::test]
async fn an_unknown_fallback_destination_never_inherits_the_quoted_alias_price() {
    let f = PaidBackup::new();
    let prices = json!({"prices":{"asked-alias":{"input":1,"output":2},"remote-ollama":null}});
    crate::spending::change(&f.store, serde_json::from_value(prices).unwrap()).unwrap();
    crate::spend_guardrails::save_price(&f.store, "asked-alias", Some(crate::spend_guardrails::TokenPrice {
        input: 2.0, output: 3.0,
    })).unwrap();
    let mut saved = config(&f.store).unwrap();
    saved.chain[0].model = "asked-alias".into();
    save_config(&f.store, saved).unwrap();
    f.configure(true, crate::config::OnLimit::Auto);
    let frame = crate::agent::RunFrame::new("turn:fallback-alias".into(), f._dir.path().into(), f.store.clone(), null_sink());
    let reply = crate::agent::in_run(frame, f.llm.chat(req(), &|_| {})).await.unwrap();
    assert_eq!(reply.model, "remote-ollama");
    let trace = crate::trace::get(&f.store, "turn:fallback-alias").unwrap().unwrap();
    let last = trace.model_attempts.last().unwrap();
    assert_eq!(last.requested.as_deref(), Some("asked-alias"));
    assert_eq!(last.reported.as_deref(), Some("remote-ollama"));
    assert_eq!((last.status.as_str(), last.billable.as_deref(), last.estimate_micros), ("unpriced", None, None));
    let denied = f.llm.chat(req(), &|_| {}).await.unwrap_err();
    assert!(crate::spending::is_stop(&denied));
    assert_eq!(f.primary.hits.load(Ordering::SeqCst), 1);
    assert_eq!(f.backup.hits.load(Ordering::SeqCst), 1);
    assert_eq!(f.store.spending_total("").unwrap(), (0.0, 1));
    let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
    assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 2_000_000, 1, 0.0));

    let rates = json!({"prices":{"remote-ollama":{"input":2,"output":4}}});
    crate::spending::change(&f.store, serde_json::from_value(rates).unwrap()).unwrap();
    f.llm.chat(req(), &|_| {}).await.unwrap();
    assert_eq!(f.backup.hits.load(Ordering::SeqCst), 2);
    assert_eq!(f.store.spending_total("").unwrap(), (6.0, 1));
    let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
    assert_eq!((day.calls, day.unpriced_calls, day.usd), (2, 1, 6.0));
}

#[tokio::test]
async fn model_retry_prices_the_accepted_request_even_under_a_server_alias() {
    for (provider, expected, unpriced) in [("http", 8.0, 0), ("anthropic", 0.0, 1)] {
        let f = PaidBackup::new();
        let prices = json!({"prices":{"retry-timeout":{"input":3,"output":5}}});
        crate::spending::change(&f.store, serde_json::from_value(prices).unwrap()).unwrap();
        let requested = ChatRequest { model: Some("remote-ollama".into()), ..req() };
        let (reply, sent) = model_retry(&f, provider, RetryPath::NextModel, requested).await;
        let reply = reply.unwrap();
        assert_eq!(sent, ["remote-ollama", "retry-timeout"]);
        assert_eq!(reply.model, if provider == "anthropic" { "provider-snapshot" } else { "retry-timeout" });
        assert_eq!(f.store.spending_total("").unwrap(), (expected, unpriced));
        let day = crate::spend_guardrails::report(&f.store).unwrap().utc;
        assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 2_000_000, unpriced, expected));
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
    let outage = hop("outage-with-ask", Some("503 Service Unavailable"));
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
    let outage = hop("outage-before-limit", Some("503 Service Unavailable"));
    f.llm.swap(outage);
    let url = format!("{}/limited", f.url);
    let mut chain = config(&f.store).unwrap();
    chain.chain.insert(0, FallbackTarget { provider: f.primary.identity.clone(), model: "remote-ollama".into(), base_url: url.clone() });
    save_config(&f.store, chain).unwrap();
    test_hops::set(&url, f.primary.clone());
    let result = f.llm.chat(req(), &|_| {}).await;
    test_hops::clear(&url);
    assert!(result.unwrap_err().to_string().contains("503"), "the owner sees what their own model said");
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

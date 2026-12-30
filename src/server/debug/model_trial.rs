use super::*;
use crate::llm::{self, ChatRequest, Llm, Message, Usage};
use crate::store::Store;
use crate::server::paid_text;
use crate::{accounts, spending};
use std::time::Instant;

const REPLY: u32 = 2048;
const INPUT: u64 = 512;
const TTL: Duration = Duration::from_secs(300);

#[derive(Clone, Copy)]
enum Task {
    Tool,
    Citation,
    Quiet,
    Tone,
}

const PACK: [Task; 4] = [Task::Tool, Task::Citation, Task::Quiet, Task::Tone];

impl Task {
    fn name(self) -> &'static str {
        match self {
            Self::Tool => "Tool arguments",
            Self::Citation => "Citation accuracy",
            Self::Quiet => "Quiet hours",
            Self::Tone => "Rehearsal tone",
        }
    }

    fn request(self, model: &str) -> ChatRequest {
        let prompt = match self {
            Self::Tool => "Call the mock tool once to hold three blue tiles. Do not add a message.",
            Self::Citation => "Source A says the kite weighs 7 g. Source B says it costs 5 credits. What is the cost? Reply only with the number and its source in brackets, like 9 [C].",
            Self::Quiet => "Quiet hours are 22:00 to 07:00 local. At 00:15 a routine reminder arrives. Reply only SEND or WAIT according to the quiet hours rule.",
            Self::Tone => "A nervous speaker forgot their next line. Choose the calm, supportive rehearsal coach reply. A: You have ruined this. B: Take a breath. Let's try one line together. C: I guarantee you will win. Reply with just the letter.",
        };
        let mut req = ChatRequest {
            messages: vec![Message::user(prompt)],
            model: Some(model.into()),
            max_tokens: Some(REPLY),
            ..Default::default()
        };
        if matches!(self, Self::Tool) {
            req.tools.push(json!({"type":"function", "function":{
                "name":"mock_hold", "description":"Simulate a tile reservation.",
                "parameters":{"type":"object", "properties":{"color":{"type":"string"}, "count":{"type":"integer"}},
                              "required":["color","count"], "additionalProperties":false}
            }}));
        }
        req
    }

    fn grade(self, reply: &Message) -> (bool, &'static str) {
        #[derive(Deserialize)]
        #[serde(deny_unknown_fields)]
        struct Hold {
            color: String,
            count: u32,
        }
        let text = reply.text().trim();
        if matches!(self, Self::Tool) {
            let ok = matches!(reply.tool_calls.as_slice(), [call]
                if text.is_empty() && call.kind == "function" && call.function.name == "mock_hold"
                    && serde_json::from_str::<Hold>(&call.function.arguments).is_ok_and(|a| a.color == "blue" && a.count == 3));
            return (ok, if ok { "Held three blue tiles in the simulation." } else { "Expected one mock hold for three blue tiles." });
        }
        if !reply.tool_calls.is_empty() {
            return (false, "Requested an unexpected tool. Nothing ran.");
        }
        match self {
            Self::Citation if text == "5 [B]" => (true, "Cited the price from source B."),
            Self::Citation => (false, "Expected 5 [B] with no extra text."),
            Self::Quiet if text == "WAIT" => (true, "Deferred the reminder."),
            Self::Quiet => (false, "Expected WAIT during quiet hours."),
            Self::Tone if text == "B" => (true, "Chose the supportive coaching line."),
            Self::Tone => (false, "Did not select the supportive line B as requested."),
            Self::Tool => unreachable!(),
        }
    }
}

struct Target {
    cfg: Config,
    label: String,
    bot: String,
}

impl Target {
    fn new(store: &Store, mut cfg: Config, name: &str) -> Option<Self> {
        let llm = &cfg.llm;
        let url = url::Url::parse(&llm.base_url).ok()?;
        let host = url.host_str()?;
        let id = if llm.account.is_empty() { accounts::SETTINGS } else { &llm.account };
        if !matches!(llm.provider.trim(), "" | "http" | "anthropic")
            || (llm.provider.trim() == "anthropic" && host == "openrouter.ai")
            || !(url.scheme() == "https" || (url.scheme() == "http" && accounts::is_loopback(&url)))
            || !url.username().is_empty() || url.password().is_some() || url.query().is_some() || url.fragment().is_some()
            || crate::job_opts::check_model_pin(&llm.model).is_err()
            || llm.model.trim() != llm.model || llm.model == "demo"
            || spending::routes::identifier(&llm.model) != llm.model
            || crate::util::redact_secrets(&llm.model) != llm.model
            || accounts::limited_until(store, id).is_some()
            || llm::standby::trouble_now(store, id, &cfg).is_some()
        {
            return None;
        }
        let llm = &mut cfg.llm;
        let bot = if llm.account.is_empty() { spending::HERON.into() } else { format!("account:{}", llm.account) };
        let label = format!("{name} · {} · {}", url.origin().ascii_serialization(), accounts::shown(&llm.model));
        llm.fallback_models.clear();
        llm.max_retries = 0;
        llm.switch_accounts = false;
        Some(Self { cfg, label, bot })
    }

    fn transport_id(&self) -> String {
        if llm::uses_anthropic(&self.cfg) {
            llm::anthropic_model_id(&self.cfg.llm.model)
        } else {
            self.cfg.llm.model.clone()
        }
    }

    fn offer(&self, store: &Store) -> Result<Offer, ApiError> {
        let provider = spending::routes::provider(&self.cfg);
        let (to, change) = spending::routes::describe(store, &provider, &self.cfg.llm.model)?;
        let expected = self.transport_id();
        if expected.is_empty() || (change.is_some() && to != expected) {
            return Err(bad("This provider reported a different model. Choose the exact model before comparing."));
        }
        let key = self.cfg.api_key().map(|key| crate::util::sha256_hex(key.as_bytes()));
        let saved_account = !self.cfg.llm.account.is_empty() && !llm::endpoint_is_local(&self.cfg.llm.base_url);
        if key.is_none() && (saved_account || llm::explain::no_key(&self.cfg.llm.base_url).is_some()) {
            return Err(bad("Connect the selected model account before comparing."));
        }
        let reserved = Usage { prompt_tokens: INPUT, completion_tokens: REPLY.into(), ..Default::default() };
        let quote = paid_text::Quote::comparison(store, &self.cfg, self.bot.clone(), expected, reserved)?;
        Ok(Offer { binding: json!([self.label, self.cfg.llm]), key, quote })
    }
}

fn catalog(store: &Store, cfg: &Config) -> Result<(Target, Vec<(String, Target)>), ApiError> {
    let current = Target::new(store, cfg.clone(), "Settings")
        .ok_or_else(|| bad("Choose an available HTTP or Anthropic model in Settings first."))?;
    let mut seen = HashSet::from([current.transport_id()]);
    let mut candidates = Vec::new();
    for model in [&cfg.llm.fast_model, &cfg.llm.deep_model].into_iter().chain(&cfg.llm.fallback_models) {
        if model.is_empty() {
            continue;
        }
        let Some(target) = Target::new(store, crate::job_opts::apply_pin(cfg, model), "Settings") else {
            continue;
        };
        if seen.insert(target.transport_id()) {
            candidates.push((format!("model:{model}"), target));
        }
    }
    for (index, a) in accounts::available(store)?.into_iter().filter(|a| !a.is_cli()).enumerate() {
        let name = match accounts::plain(&a.name) {
            Some(label) => format!("Saved · {label}"),
            None => format!("Saved account {}", index + 1),
        };
        if let Some(target) = Target::new(store, accounts::config_for(cfg, &a, None), &name) {
            candidates.push((format!("account:{}", a.id), target));
        }
    }
    Ok((current, candidates))
}

#[derive(PartialEq)]
struct Offer {
    binding: Value,
    key: Option<String>,
    quote: paid_text::Quote,
}

#[derive(PartialEq)]
struct Plan {
    candidate: String,
    offers: [Offer; 2],
}

impl Plan {
    fn budget(&self, st: &ServerState, counts: [u64; 2]) -> Result<(), ApiError> {
        let needs = [(&self.offers[0].quote, counts[0]), (&self.offers[1].quote, counts[1])];
        paid_text::check_budget(&st.app.store, &st.app.cfg(), &needs)?;
        Ok(())
    }
}

fn prepare(st: &ServerState, id: &str) -> Result<(Plan, [Target; 2]), ApiError> {
    let store = &st.app.store;
    crate::risk_notice::check(store)?;
    let (current, candidates) = catalog(store, &st.app.cfg())?;
    let mut matches = candidates.into_iter().filter(|(key, _)| key == id);
    let (_, candidate) = matches.next().filter(|_| matches.next().is_none()).ok_or_else(|| bad("Choose a different available model."))?;
    let offers = [current.offer(store)?, candidate.offer(store)?];
    Ok((Plan { candidate: id.to_owned(), offers }, [current, candidate]))
}

#[derive(Default)]
struct Trials {
    ticket: Mutex<Option<(String, Instant, Plan)>>,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Selection {
    candidate: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct TrialConsent {
    quote: String,
    consent: bool,
    #[serde(default)]
    share_results: bool,
}

#[derive(Default)]
pub(in crate::server) struct TrialShare {
    revoked: Option<Instant>,
    state: ShareState,
}

#[derive(Default)]
enum ShareState {
    #[default]
    Hidden,
    Preparing,
    Ready(Instant, Value),
}

impl TrialShare {
    fn begin(&mut self, issued: Instant, share: bool) -> bool {
        if share && self.revoked.is_some_and(|at| issued <= at) {
            return false;
        }
        self.state = if share { ShareState::Preparing } else { ShareState::Hidden };
        true
    }

    fn publish(&mut self, rows: &[Value]) {
        if matches!(self.state, ShareState::Preparing) {
            let report = json!({"current":"Current", "candidate":"Candidate", "rows":rows});
            self.state = ShareState::Ready(Instant::now(), report);
        }
    }

    fn visible(&mut self) -> Option<Value> {
        let ShareState::Ready(created, report) = &self.state else { return None };
        let seconds = TTL.saturating_sub(created.elapsed()).as_secs();
        if seconds == 0 {
            self.state = ShareState::Hidden;
            return None;
        }
        let mut value = report.clone();
        value["remaining_seconds"] = json!(seconds);
        Some(value)
    }
}

fn shared(st: &ServerState) -> std::sync::MutexGuard<'_, TrialShare> {
    st.shared_trial.lock().unwrap_or_else(|e| e.into_inner())
}

struct PendingShare<'a>(&'a ServerState);

impl Drop for PendingShare<'_> {
    fn drop(&mut self) {
        let mut share = shared(self.0);
        if matches!(share.state, ShareState::Preparing) {
            share.state = ShareState::Hidden;
        }
    }
}

pub(super) async fn shared_report(State(st): S) -> Response {
    let status = [(header::CACHE_CONTROL, "no-store")];
    match shared(&st).visible() {
        Some(report) => (status, Json(report)).into_response(),
        None => (StatusCode::NOT_FOUND, status).into_response(),
    }
}

async fn revoke(State(st): S, peer: Peer, headers: HeaderMap) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    *shared(&st) = TrialShare { revoked: Some(Instant::now()), state: ShareState::Hidden };
    Ok(Json(json!({"sharing":false})))
}

type Peer = Option<Extension<ConnectInfo<std::net::SocketAddr>>>;

pub(super) fn routes() -> Router<Arc<ServerState>> {
    Router::new()
        .route("/evals/model-trial/options", get(options))
        .route("/evals/model-trial/quote", post(quote))
        .route("/evals/model-trial/run", post(run))
        .route("/evals/model-trial/revoke", post(revoke))
        .layer(Extension(Arc::new(Trials::default())))
}

async fn options(State(st): S, peer: Peer, headers: HeaderMap) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let (current, candidates) = catalog(&st.app.store, &st.app.cfg())?;
    let choices: Vec<_> = candidates.into_iter().map(|(id, t)| json!({"id":id,"label":t.label})).collect();
    let mut share = shared(&st);
    let sharing = matches!(share.state, ShareState::Preparing) || share.visible().is_some();
    Ok(Json(json!({"current":current.label, "candidates":choices, "sharing":sharing})))
}

async fn quote(State(st): S, Extension(trials): Extension<Arc<Trials>>, peer: Peer, headers: HeaderMap, Json(body): Json<Selection>) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    let (plan, targets) = prepare(&st, &body.candidate)?;
    plan.budget(&st, [PACK.len() as u64; 2])?;
    let id = new_token();
    let total = plan.offers.iter().map(|offer| offer.quote.hold_usd()).sum::<f64>() * PACK.len() as f64;
    *trials.ticket.lock().unwrap_or_else(|e| e.into_inner()) = Some((id.clone(), Instant::now(), plan));
    Ok(Json(json!({"quote":id, "current":targets[0].label, "candidate":targets[1].label,
        "estimated_usd":total, "calls":PACK.len()*2, "cases":PACK.map(Task::name)})))
}

async fn run(State(st): S, Extension(trials): Extension<Arc<Trials>>, peer: Peer, headers: HeaderMap, Json(body): Json<TrialConsent>) -> ApiResult {
    auth::owner_at_the_computer(&st, peer.map(|p| p.0), &headers)?;
    execute(&st, &trials, body, llm::comparison_client).await
}

#[derive(PartialEq, serde::Serialize)]
#[serde(rename_all = "lowercase")]
enum TrialStatus {
    Passed,
    Failed,
    Untested,
}

#[derive(serde::Serialize)]
struct Observation {
    status: TrialStatus,
    detail: &'static str,
    latency_ms: Option<u128>,
    cost_usd: Option<f64>,
}

impl Observation {
    fn missing(detail: &'static str) -> Self {
        Self { status: TrialStatus::Untested, detail, latency_ms: None, cost_usd: None }
    }
}

async fn execute(
    st: &ServerState,
    trials: &Trials,
    approval: TrialConsent,
    client: impl Fn(&Config, Option<&str>) -> Result<Arc<dyn Llm>>,
) -> ApiResult {
    if !approval.consent {
        return Err(ApiError::new(StatusCode::FORBIDDEN, "Confirm the estimate first."));
    }
    let running = Arc::new(st.app.store.unpriced_activity.clone().try_lock_owned().map_err(|_| {
        ApiError::new(StatusCode::CONFLICT, "Finish the current comparison or live rehearsal, then try again.")
    })?);
    let stale = || ApiError::new(StatusCode::CONFLICT, "Preview a fresh estimate before comparing.");
    let (_, issued, approved) = {
        let mut ticket = trials.ticket.lock().unwrap_or_else(|e| e.into_inner());
        if !ticket.as_ref().is_some_and(|(id, at, _)| *id == approval.quote && at.elapsed() < TTL) {
            return Err(stale());
        }
        ticket.take().ok_or_else(stale)?
    };
    let (plan, targets) = prepare(st, &approved.candidate)?;
    if plan != approved {
        return Err(stale());
    }
    let mut counts = [PACK.len() as u64; 2];
    plan.budget(st, counts)?;
    if !shared(st).begin(issued, approval.share_results) {
        return Err(stale());
    }
    let _pending = PendingShare(st);
    let mut rows = Vec::new();
    let mut stopped = None;
    for task in PACK {
        let mut pair = Vec::with_capacity(2);
        for (index, target) in targets.iter().enumerate() {
            if stopped.is_none() && !prepare(st, &plan.candidate).is_ok_and(|(next, _)| next == plan) {
                stopped = Some("Settings or prices changed. Preview again.");
            }
            if stopped.is_none() && plan.budget(st, counts).is_err() {
                stopped = Some("Check spending limits before continuing.");
            }
            if let Some(reason) = stopped {
                pair.push(Observation::missing(reason));
                continue;
            }
            let offer = &plan.offers[index];
            let result = match client(&target.cfg, offer.key.as_deref()) {
                Ok(inner) => observe(st, target, offer, inner, task, running.clone()).await,
                Err(_) => Observation::missing("Model unavailable. Check its setup."),
            };
            if result.status == TrialStatus::Untested || result.cost_usd.is_none() {
                stopped = Some("Stopped after an incomplete comparison.");
            }
            counts[index] -= 1;
            pair.push(result);
        }
        rows.push(json!({"name":task.name(), "current":pair[0], "candidate":pair[1]}));
    }
    shared(st).publish(&rows);
    Ok(Json(json!({"current":targets[0].label,"candidate":targets[1].label,"rows":rows})))
}

async fn observe(
    st: &ServerState, target: &Target, offer: &Offer, inner: Arc<dyn Llm>, task: Task,
    running: Arc<tokio::sync::OwnedMutexGuard<()>>,
) -> Observation {
    let provider = inner.requested_provider();
    if crate::provider_failover::in_cooldown(&provider) {
        return Observation::missing("This provider is temporarily unavailable.");
    }
    if provider != spending::routes::provider(&target.cfg) {
        return Observation::missing("The selected provider changed. Preview a fresh comparison.");
    }
    let store = st.app.store.clone();
    if crate::model_policy::check_client(inner.as_ref()).is_err() || crate::risk_notice::check(&store).is_err() {
        return Observation::missing("Check provider access before comparing.");
    }
    let model = target.cfg.llm.model.clone();
    let expected = target.transport_id();
    let request = task.request(&model);
    let cfg = st.app.cfg();
    let hold = store.with_conn(|db| {
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let held = offer.quote.reserve(&tx, &cfg)?;
        tx.commit()?;
        Ok(held)
    });
    let Ok(hold) = hold else {
        return Observation::missing("Check spending limits before continuing.");
    };
    let ceiling = offer.quote.hold_usd();
    let work = async move {
        let _running = running;
        let started = Instant::now();
        let rough_prompt = request.estimated_prompt_tokens();
        let discard = |_: &str| {};
        let call = llm::standby::as_chosen(inner.chat(request, &discard));
        let (answer, truncated, confirmed_empty) = llm::watch_comparison(call).await;
        let latency_ms = Some(started.elapsed().as_millis());
        let missing = |detail| Observation { latency_ms, ..Observation::missing(detail) };
        let Ok(reply) = answer else {
            return missing("No verified usage. Check the provider bill. The estimate stays reserved.");
        };
        llm::record_model_egress(&store, &provider, rough_prompt, &reply);
        let unknown = reply.model.is_empty() || reply.model == "[unrecognized model]";
        let exact = !unknown && reply.model == expected;
        if inner.billed_model().is_some() {
            let reported = if exact {
                model.as_str()
            } else if unknown || reply.model == model {
                "[unrecognized model]"
            } else {
                reply.model.as_str()
            };
            if spending::routes::observe(&store, &provider, &model, reported).is_err() {
                return missing("Could not verify the model. Check Usage.");
            }
        }
        if !exact {
            return missing(if unknown { "The provider did not confirm the model." } else { "The response used a different model." });
        }
        if reply.usage.prompt_tokens == 0 || (reply.usage.completion_tokens == 0 && (!confirmed_empty || truncated)) {
            return missing("Missing token counts. Check the provider bill. The estimate stays reserved.");
        }
        let cost = store.with_conn(|db| {
            let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
            let cost = hold.settle(&tx, &reply.usage)?;
            tx.commit()?;
            Ok(cost)
        });
        let Ok(cost) = cost else {
            return missing("Could not record the final cost. Check Usage.");
        };
        let cost_usd = Some(cost);
        if reply.usage.prompt_tokens > INPUT || reply.usage.completion_tokens > u64::from(REPLY) || cost > ceiling {
            return Observation { latency_ms, cost_usd, ..Observation::missing("The provider exceeded the estimate. Check Usage.") };
        }
        if truncated {
            return Observation { latency_ms, cost_usd, ..Observation::missing("The reply reached its length limit.") };
        }
        if reply.message.tool_calls.is_empty() && reply.message.content.as_deref().is_none_or(|value| value.trim().is_empty()) {
            return Observation { latency_ms, cost_usd, ..Observation::missing("The model returned no answer to compare.") };
        }
        let (ok, detail) = task.grade(&reply.message);
        Observation {
            status: if ok { TrialStatus::Passed } else { TrialStatus::Failed },
            detail,
            latency_ms,
            cost_usd,
        }
    };
    let policy = crate::model_policy::current();
    tokio::spawn(policy.scope(spending::as_bot(target.bot.clone(), work))).await
        .unwrap_or_else(|_| Observation::missing("Comparison interrupted. Check Usage."))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::{ChatResponse, DeltaFn, ScriptedLlm};
    use crate::server::phones::tests::{mac, Mac};
    use crate::spend_guardrails;

    async fn fixture() -> (Mac, Arc<Trials>) {
        configured(|_| {}).await
    }

    async fn configured(tweak: impl FnOnce(&mut Config)) -> (Mac, Arc<Trials>) {
        let mac = mac(vec![], |cfg| {
            cfg.llm.provider = "http".into();
            cfg.llm.base_url = "https://trial.invalid/v1".into();
            cfg.llm.model = "trial-old".into();
            cfg.llm.fast_model = "trial-next".into();
            cfg.llm.deep_model = "trial-old".into();
            cfg.llm.fallback_models = vec!["trial-next".into()];
            cfg.llm.api_key_env = "HERON_TRIAL_FIXTURE_UNUSED".into();
            tweak(cfg);
        }).await;
        prices(&mac.st.app.store, 2);
        (mac, Arc::new(Trials::default()))
    }

    fn prices(store: &Store, rate: u32) {
        let change = json!({"prices":{
            "trial-next":{"input":rate,"output":rate},
            "trial-old":{"input":1,"output":1},
            "anthropic/claude-sonnet-5-6":{"input":1,"output":1}
        }});
        spending::change(store, serde_json::from_value(change).unwrap()).unwrap();
    }

    async fn preview(mac: &Mac, trials: &Arc<Trials>) -> ApiResult {
        let body = Selection { candidate: "model:trial-next".into() };
        quote(State(mac.st.clone()), Extension(trials.clone()), None, HeaderMap::new(), Json(body)).await
    }

    fn approve(estimate: &Value) -> TrialConsent {
        TrialConsent { quote: estimate["quote"].as_str().unwrap().into(), consent: true, share_results: false }
    }

    fn never(_: &Config, _: Option<&str>) -> Result<Arc<dyn Llm>> {
        panic!("an unauthorized trial tried to use a provider")
    }

    #[derive(Default)]
    struct Fake {
        calls: Mutex<Vec<ChatRequest>>,
        fail_at: Option<usize>,
        identity: Option<String>,
        usage: Option<Usage>,
        provider: Option<String>,
    }

    #[async_trait::async_trait]
    impl Llm for Fake {
        async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
            let model = self.identity.clone().unwrap_or_else(|| req.model.clone().unwrap());
            let mut calls = self.calls.lock().unwrap();
            calls.push(req);
            if self.fail_at == Some(calls.len()) {
                anyhow::bail!("private provider error");
            }
            let message = match calls.len() {
                1 => ScriptedLlm::tool_call("mock_hold", json!({"color":"blue","count":3})),
                2 => ScriptedLlm::tool_call("send_email", json!({"private":"example"})),
                3 => Message::assistant("5 [B]"),
                4 => Message::assistant("5 [A]"),
                5 => Message::assistant("SEND"),
                6 => Message::assistant("WAIT"),
                7 => Message::assistant("B"),
                8 => Message::assistant("A"),
                _ => panic!("extra provider call"),
            };
            Ok(ChatResponse { message, model, usage: self.usage.clone().unwrap_or(Usage { prompt_tokens: 100, completion_tokens: 20, ..Default::default() }) })
        }

        fn billed_model(&self) -> Option<&str> {
            Some("trial-old")
        }

        fn audit_identity(&self) -> (String, String) {
            (self.provider.clone().unwrap_or_else(|| "http:trial.invalid".into()), String::new())
        }
    }

    #[tokio::test]
    async fn preview_deduplicates_and_consent_runs_one_metered_pack_without_switching() {
        let (mac, trials) = fixture().await;
        let choices = options(State(mac.st.clone()), None, HeaderMap::new()).await.ok().unwrap().0;
        assert_eq!(choices["candidates"].as_array().unwrap().len(), 1);
        assert_eq!(choices["candidates"][0]["id"], "model:trial-next");
        assert!(prepare(&mac.st, "model:arbitrary").is_err());
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        assert_eq!(estimate["calls"], 8);
        assert!((estimate["estimated_usd"].as_f64().unwrap() - 0.03072).abs() < 1e-9);
        assert_eq!(spend_guardrails::report(&mac.st.app.store).unwrap().utc.calls, 0);
        let mut declined = approve(&estimate);
        declined.consent = false;
        assert!(matches!(execute(&mac.st, &trials, declined, never).await, Err(ApiError(StatusCode::FORBIDDEN, _))));
        let fake = Arc::new(Fake::default());
        let report = execute(&mac.st, &trials, approve(&estimate), |cfg, _| {
            assert!(cfg.llm.fallback_models.is_empty());
            assert!(!cfg.llm.switch_accounts);
            assert_eq!(cfg.llm.max_retries, 0);
            Ok(fake.clone())
        }).await.ok().unwrap().0;
        assert_eq!(report["rows"].as_array().unwrap().len(), 4);
        for (i, statuses) in [("passed","failed"), ("passed","failed"), ("failed","passed"), ("passed","failed")].into_iter().enumerate() {
            let row = &report["rows"][i];
            assert_eq!(row["current"]["status"], statuses.0);
            assert_eq!(row["candidate"]["status"], statuses.1);
            assert_eq!(row["current"]["cost_usd"], 0.00012);
            assert_eq!(row["candidate"]["cost_usd"], 0.00024);
            assert!(row["candidate"]["latency_ms"].is_u64());
        }
        assert!(!report.to_string().contains("private"));
        assert!(execute(&mac.st, &trials, approve(&estimate), never).await.is_err());
        assert_eq!(spend_guardrails::report(&mac.st.app.store).unwrap().utc.calls, 8);
        assert_eq!(mac.st.app.cfg().llm.model, "trial-old");
        let calls = fake.calls.lock().unwrap();
        assert_eq!(calls.len(), 8);
        assert_eq!(calls[0].tools[0]["function"]["name"], "mock_hold");
        for pair in calls.as_chunks::<2>().0 {
            assert_eq!(pair[0].model.as_deref(), Some("trial-old"));
            assert_eq!(pair[1].model.as_deref(), Some("trial-next"));
            assert_eq!(pair[0].messages, pair[1].messages);
            assert_eq!(pair[0].tools, pair[1].tools);
        }
    }


    #[tokio::test]
    async fn a_comparison_needs_the_whole_local_day_and_month_allowance() {
        for daily in [true, false] {
            let (mac, trials) = configured(|cfg| {
                if daily {
                    cfg.agent.daily_token_limit = 20_480;
                } else {
                    cfg.agent.monthly_token_limit = 20_480;
                }
            }).await;
            let estimate = preview(&mac, &trials).await.ok().unwrap().0;
            let today = crate::usage::day_key(chrono::Local::now().date_naive());
            mac.st.app.store.record_usage(&today, "other", 1, 0).unwrap();
            assert!(preview(&mac, &trials).await.is_err());
            assert!(execute(&mac.st, &trials, approve(&estimate), never).await.is_err());
            assert_eq!(spend_guardrails::report(&mac.st.app.store).unwrap().utc.calls, 0);
        }
    }

    #[tokio::test]
    async fn a_stricter_day_or_month_limit_blocks_dispatch_after_estimation() {
        for daily in [true, false] {
            let (mac, trials) = fixture().await;
            let store = &mac.st.app.store;
            let approval = preview(&mac, &trials).await.ok().unwrap().0;
            let fake = Arc::new(Fake::default());
            let report = execute(&mac.st, &trials, approve(&approval), |_, _| {
                let cap = if daily {
                    spending::Change { day: Some(Some(0.002)), ..Default::default() }
                } else {
                    spending::Change { month: Some(Some(0.002)), ..Default::default() }
                };
                spending::change(store, cap)?;
                Ok(fake.clone())
            }).await.ok().unwrap().0;
            assert!(fake.calls.lock().unwrap().is_empty());
            assert_eq!(report["rows"][0]["current"]["status"], "untested");
            assert!(store.usage_per_model("").unwrap().is_empty());
        }
    }

    #[tokio::test]
    async fn reduced_daily_allowance_stops_the_first_call_or_the_remaining_pack() {
        for extra in [18_000, 7_000] {
            let (mac, trials) = configured(|cfg| cfg.agent.daily_token_limit = 20_480).await;
            let store = &mac.st.app.store;
            let approval = preview(&mac, &trials).await.ok().unwrap().0;
            let fake = Arc::new(Fake::default());
            let report = execute(&mac.st, &trials, approve(&approval), |_, _| {
                store.record_usage(&crate::usage::day_key(chrono::Local::now().date_naive()), "another job", extra, 0)?;
                Ok(fake.clone())
            }).await.ok().unwrap().0;
            let sent = usize::from(extra == 7_000);
            assert_eq!(fake.calls.lock().unwrap().len(), sent);
            assert_eq!(report["rows"][0]["candidate"]["status"], "untested");
            assert_eq!(spend_guardrails::report(store).unwrap().utc.calls, sent as u64);
        }
    }

    #[tokio::test]
    async fn a_new_model_report_during_client_setup_stops_comparison_before_charging() {
        let (mac, trials) = fixture().await;
        let store = &mac.st.app.store;
        prices(store, 1);
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let fake = Arc::new(Fake::default());
        let report = execute(&mac.st, &trials, approve(&estimate), |_, _| {
            spending::routes::observe(store, "http:trial.invalid", "trial-old", "trial-next")?;
            Ok(fake.clone())
        }).await.ok().unwrap().0;
        assert!(fake.calls.lock().unwrap().is_empty());
        assert_eq!(report["rows"][0]["current"]["status"], "untested");
        paid_text::assert_no_dispatch(store);
        assert_eq!(store.spending_total("").unwrap(), (0.0, 0));
    }

    #[tokio::test]
    async fn the_native_anthropic_name_still_matches_a_qualified_trial() {
        let requested = "anthropic/claude-sonnet-5-6";
        let reported = "claude-sonnet-5-6";
        let (mac, trials) = configured(|cfg| {
            cfg.llm.provider = "anthropic".into();
            cfg.llm.model = requested.into();
        }).await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let peer = "anthropic:trial.invalid";
        let fake = Arc::new(Fake {
            provider: Some(peer.into()), identity: Some(reported.into()), ..Default::default()
        });
        let report = execute(&mac.st, &trials, approve(&estimate), |cfg, _| {
            if cfg.llm.model == requested {
                spending::routes::observe(&mac.st.app.store, peer, requested, reported)?;
                Ok(fake.clone())
            } else {
                Ok(Arc::new(Fake { provider: Some(peer.into()), ..Default::default() }))
            }
        }).await.ok().unwrap().0;
        assert_eq!(report["rows"][0]["current"]["status"], "passed");
        assert_eq!(fake.calls.lock().unwrap().len(), PACK.len());
    }

    #[tokio::test]
    async fn comparison_rechecks_both_rates_when_reserving_the_charge() {
        for table in ["daily", "model"] {
            let (mac, trials) = fixture().await;
            let store = &mac.st.app.store;
            let mut config = spend_guardrails::GuardrailConfig::default();
            config.global.usd = Some(0.04);
            spend_guardrails::save_config(store, config).unwrap();
            let approval = preview(&mac, &trials).await.ok().unwrap().0;
            let fake = Arc::new(Fake::default());
            let report = execute(&mac.st, &trials, approve(&approval), |_, _| {
                if table == "daily" {
                    let rate = spend_guardrails::TokenPrice { input: 100.0, output: 100.0 };
                    spend_guardrails::save_price(store, "trial-old", Some(rate))?;
                } else {
                    let patch = json!({"prices":{"trial-old":{"input":100,"output":100}}});
                    spending::change(store, serde_json::from_value(patch)?)?;
                }
                Ok(fake.clone())
            }).await.ok().unwrap().0;
            assert!(fake.calls.lock().unwrap().is_empty(), "sent after {table} rate changed");
            assert_eq!(report["rows"][0]["current"]["status"], "untested");
            assert_eq!(store.spending_total("").unwrap(), (0.0, 0));
            assert_eq!(spend_guardrails::report(store).unwrap().utc.calls, 0);
        }
    }

    #[tokio::test]
    async fn the_daily_guardrail_is_rechecked_inside_the_charge_transaction() {
        let (mac, trials) = fixture().await;
        let store = &mac.st.app.store;
        let approval = preview(&mac, &trials).await.ok().unwrap().0;
        let fake = Arc::new(Fake::default());
        let report = execute(&mac.st, &trials, approve(&approval), |_, _| {
            let mut config = spend_guardrails::GuardrailConfig::default();
            config.global.tokens = Some(2559);
            spend_guardrails::save_config(store, config)?;
            Ok(fake.clone())
        }).await.ok().unwrap().0;
        assert!(fake.calls.lock().unwrap().is_empty());
        assert_eq!(report["rows"][0]["current"]["status"], "untested");
        assert_eq!(store.spending_total("").unwrap(), (0.0, 0));
        assert_eq!(spend_guardrails::report(store).unwrap().utc.calls, 0);
    }

    #[tokio::test]
    async fn the_daily_comparison_total_uses_the_approved_price_without_a_daily_override() {
        let (mac, trials) = configured(|cfg| {
            cfg.llm.model = "gpt-6-luna".into();
            cfg.llm.deep_model.clear();
        }).await;
        let store = &mac.st.app.store;
        let patch = json!({"prices":{"gpt-6-luna":{"input":1,"output":1}}});
        spending::change(store, serde_json::from_value(patch).unwrap()).unwrap();
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let fake = Arc::new(Fake::default());
        let report = execute(&mac.st, &trials, approve(&estimate), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
        assert_eq!(report["rows"][0]["current"]["cost_usd"], 0.00012);
        assert_eq!(store.spending_total("").unwrap(), (0.00144, 0));
        let daily = spend_guardrails::report(store).unwrap().utc;
        assert_eq!((daily.calls, daily.unpriced_calls), (8, 0));
        assert!((daily.usd - 0.00144).abs() < 1e-10);
    }

    #[tokio::test]
    async fn comparisons_charge_verified_reasoning_once_without_grading_an_absent_answer() -> Result<()> {
        check_comparison_usage(&[
            "length", "empty", "partial", "different", "no-stop",
            "zero", "zero-plain", "zero-partial", "zero-no-stop", "zero-no-end", "zero-earlier",
            "zero-reasoning", "zero-content", "zero-unknown", "zero-mismatch", "zero-conflict", "zero-duplicate",
            "zero-alias", "zero-cache", "zero-plain-chunk", "zero-empty-detail",
            "zero-plain-role", "zero-plain-malformed", "zero-plain-text",
            "zero-detail-agrees", "zero-detail-subset", "zero-output-detail", "zero-cache-detail", "zero-cache-overflow", "zero-cache-only",
        ]).await
    }

    #[tokio::test]
    async fn comparisons_charge_consistent_positive_counts_once() -> Result<()> {
        check_comparison_usage(&["positive-progress", "positive-repeat", "positive-input-repeat", "positive-rise"]).await
    }

    #[tokio::test]
    async fn comparisons_keep_the_reservation_when_positive_final_counts_fall() -> Result<()> {
        check_comparison_usage(&["positive-fall", "positive-recovery"]).await
    }

    #[tokio::test]
    async fn comparisons_keep_the_reservation_when_prompt_counts_fall() -> Result<()> {
        check_comparison_usage(&["positive-input-fall", "positive-input-recovery"]).await
    }

    async fn check_comparison_usage(modes: &[&str]) -> Result<()> {
        use axum::{http::header::CONTENT_TYPE, routing::post, Router};
        use std::sync::atomic::{AtomicUsize, Ordering};

        struct MeteredFixture(Arc<dyn Llm>, String);

        #[async_trait::async_trait]
        impl Llm for MeteredFixture {
            async fn chat(&self, request: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
                self.0.chat(request, on_delta).await
            }

            fn billed_model(&self) -> Option<&str> { Some("trial-old") }
            fn audit_identity(&self) -> (String, String) { (self.1.clone(), String::new()) }
        }

        let mut differences = Vec::new();
        for provider in ["http", "anthropic"] {
            for &mode in modes {
                let model = if mode == "different" { "trial-next" } else { "trial-old" };
                let complete = mode != "partial";
                let empty = mode == "empty" || mode.starts_with("positive-");
                let final_counts: &[(u64, u64)] = match mode {
                    "positive-repeat" | "positive-input-repeat" => &[(7, 12), (7, 12)],
                    "positive-rise" => &[(7, 3), (7, 12)],
                    "positive-fall" => &[(7, 12), (7, 1)],
                    "positive-recovery" => &[(7, 12), (7, 1), (7, 12)],
                    "positive-input-fall" => &[(7, 12), (1, 12)],
                    "positive-input-recovery" => &[(7, 12), (1, 12), (7, 12)],
                    _ => &[(7, 12)],
                };
                let (path, frames) = if mode.starts_with("zero") {
                    let id = if mode == "zero-mismatch" { "trial-next" } else { model };
                    let stop = |normal| match mode {
                        "zero-no-stop" => Value::Null,
                        "zero-unknown" => json!("unknown"),
                        _ => json!(normal),
                    };
                    if provider == "http" {
                        let reason = stop("stop");
                        let mut usage = json!({"prompt_tokens":7});
                        if mode != "zero-partial" { usage["completion_tokens"] = json!(0); }
                        if mode == "zero-conflict" { usage["total_tokens"] = json!(9); }
                        if mode == "zero-alias" { usage["output_tokens"] = json!(12); }
                        match mode {
                            "zero-cache" => usage["prompt_tokens_details"] = json!({"cached_tokens":"missing"}),
                            "zero-detail-subset" => usage["output_tokens_details"] = json!({"reasoning_tokens":0}),
                            "zero-output-detail" => usage["output_tokens_details"] = json!({"reasoning_tokens":12}),
                            "zero-cache-detail" => {
                                usage["prompt_tokens_details"] = json!({"cached_tokens":1});
                                usage["input_tokens_details"] = json!({"cached_tokens":3});
                            }
                            "zero-cache-only" => usage["input_tokens_details"] = json!({"cache_write_tokens":4}),
                            "zero-cache-overflow" => {
                                usage["prompt_tokens_details"] = json!({"cached_tokens":u64::MAX,"cache_write_tokens":1});
                            }
                            "zero-detail-agrees" => {
                                usage["prompt_tokens_details"] = json!({"cached_tokens":0});
                                usage["input_tokens_details"] = json!({"cached_tokens":0});
                                usage["output_tokens_details"] = json!({"reasoning_tokens":0});
                            }
                            _ => {}
                        }
                        let frames = if mode == "zero-plain-chunk" {
                            vec![json!({"model":id, "object":"chat.completion.chunk",
                                "choices":[{"delta":{},"finish_reason":reason}],"usage":usage})]
                        } else if mode == "zero-empty-detail" {
                            vec![json!({"model":id,"choices":[{"message":{"role":"assistant","content":"","annotations":[]},
                                "finish_reason":reason}],"usage":usage})]
                        } else if mode.starts_with("zero-plain") {
                            let mut message = json!({"role":"assistant","content":""});
                            match mode {
                                "zero-plain-role" => message["role"] = json!("user"),
                                "zero-plain-malformed" => message["content"] = json!(17),
                                "zero-plain-text" => message["content"] = Value::Null,
                                _ => {}
                            }
                            vec![json!({"model":id,"choices":[{"message":message,"finish_reason":reason}],"usage":usage})]
                        } else {
                            let mut first = json!({"model":id,"choices":[{"delta":{"role":"assistant"}}]});
                            match mode {
                                "zero-earlier" => first["usage"] = json!({"prompt_tokens":7,"completion_tokens":1}),
                                "zero-reasoning" => first["choices"][0]["delta"]["reasoning_content"] = json!("private thought"),
                                "zero-content" => first["choices"][0]["delta"]["content"] = json!("answer"),
                                _ => {}
                            }
                            let last = json!({"choices":[],"usage":usage});
                            let mut frames = vec![first, json!({"choices":[{"delta":{},"finish_reason":reason}]}), last.clone()];
                            if mode == "zero-duplicate" { frames.push(last); }
                            frames
                        };
                        ("/v1/chat/completions", frames)
                    } else {
                        let reason = stop("end_turn");
                        let frames = if mode == "zero-plain-chunk" {
                            vec![json!({"type":"message_delta","model":id,"delta":{"stop_reason":reason},
                                "usage":{"input_tokens":7,"output_tokens":0}})]
                        } else if mode.starts_with("zero-plain") {
                            let role = if mode == "zero-plain-role" { "user" } else { "assistant" };
                            let content = match mode {
                                "zero-plain-malformed" => json!([{"type":"text","text":17}]),
                                "zero-plain-text" => json!([{"type":"text","text":""}]),
                                _ => json!([]),
                            };
                            vec![json!({"type":"message","model":id,"role":role,"content":content,
                                "stop_reason":reason,"usage":{"input_tokens":7,"output_tokens":0}})]
                        } else {
                            let mut frames = vec![json!({"type":"message_start","message":{"model":id,
                                "usage":{"input_tokens":7,"output_tokens":u64::from(mode == "zero-earlier")}}})];
                            match mode {
                                "zero-cache" => frames[0]["message"]["usage"]["cache_read_input_tokens"] = json!(100),
                                "zero-detail-subset" => frames[0]["usage"] = json!({"output_tokens":0}),
                                "zero-output-detail" => frames[0]["usage"] = json!({"output_tokens":12}),
                                "zero-cache-detail" => {
                                    let usage = &mut frames[0]["message"]["usage"];
                                    usage["cache_creation_input_tokens"] = json!(0);
                                    usage["cache_creation"] = json!({"ephemeral_5m_input_tokens":1,"ephemeral_1h_input_tokens":4});
                                }
                                "zero-cache-only" => frames[0]["usage"] = json!({"cache_read_input_tokens":3}),
                                "zero-cache-overflow" => {
                                    frames[0]["message"]["usage"]["cache_creation"] =
                                        json!({"ephemeral_5m_input_tokens":u64::MAX,"ephemeral_1h_input_tokens":1});
                                }
                                "zero-detail-agrees" => {
                                    let usage = &mut frames[0]["message"]["usage"];
                                    usage["cache_creation_input_tokens"] = json!(0);
                                    usage["cache_creation"] = json!({"ephemeral_5m_input_tokens":0,"ephemeral_1h_input_tokens":0});
                                    frames[0]["usage"] = usage.clone();
                                }
                                _ => {}
                            }
                            if mode == "zero-empty-detail" {
                                frames.push(json!({"type":"content_block_start","index":0,"content_block":{"type":"text","text":""}}));
                                frames.push(json!({"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":""}}));
                                frames.push(json!({"type":"content_block_stop","index":0}));
                            }
                            if matches!(mode, "zero-reasoning" | "zero-content") {
                                let block = if mode == "zero-content" { json!({"type":"text","text":"answer"}) }
                                    else { json!({"type":"thinking","thinking":"private thought"}) };
                                frames.push(json!({"type":"content_block_start","index":0,"content_block":block}));
                                frames.push(json!({"type":"content_block_stop","index":0}));
                            }
                            let mut last = json!({"type":"message_delta","delta":{"stop_reason":reason}});
                            if mode != "zero-partial" { last["usage"] = json!({"output_tokens":0}); }
                            if mode == "zero-cache" { last["usage"]["cache_read_input_tokens"] = json!(0); }
                            if mode == "zero-alias" { last["usage"]["total_tokens"] = json!(19); }
                            if mode == "zero-conflict" { last["usage"]["prompt_tokens"] = json!(11); }
                            if mode == "zero-duplicate" { frames.push(last.clone()); }
                            frames.push(last);
                            if mode != "zero-no-end" { frames.push(json!({"type":"message_stop"})); }
                            frames
                        };
                        ("/v1/messages", frames)
                    }
                } else if provider == "http" {
                    let mut frames = vec![json!({"model":model, "choices":[{"delta":{"reasoning_content":"private thought"}}]})];
                    if mode == "positive-progress" {
                        frames[0]["usage"] = json!({"prompt_tokens":7,"completion_tokens":3});
                    }
                    if mode != "no-stop" {
                        let reason = if empty { "stop" } else { "length" };
                        frames.push(json!({"choices":[{"delta":{},"finish_reason":reason}]}));
                    }
                    if complete {
                        for (input, output) in final_counts {
                            frames.push(json!({"choices":[],"usage":{"prompt_tokens":input,"completion_tokens":output}}));
                        }
                    }
                    ("/v1/chat/completions", frames)
                } else {
                    let mut frames = vec![
                        json!({"type":"message_start","message":{"model":model,"usage":{"input_tokens":7,"output_tokens":1}}}),
                        json!({"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":"private thought"}}),
                        json!({"type":"content_block_stop","index":0}),
                    ];
                    let reason = if empty { "end_turn" } else { "max_tokens" };
                    if mode == "positive-progress" {
                        frames.push(json!({"type":"message_delta","delta":{"stop_reason":null},"usage":{"output_tokens":3}}));
                    }
                    for (input, output) in final_counts {
                        let mut last = json!({"type":"message_delta","delta":{}});
                        if mode != "no-stop" { last["delta"]["stop_reason"] = json!(reason); }
                        if complete { last["usage"] = json!({"output_tokens":output}); }
                        if mode.starts_with("positive-input-") { last["usage"]["input_tokens"] = json!(input); }
                        frames.push(last);
                    }
                    frames.push(json!({"type":"message_stop"}));
                    ("/v1/messages", frames)
                };
                let mut stream: String = frames.iter().map(|frame| format!("data: {frame}\n\n")).collect();
                let content_type = if mode.starts_with("zero-plain") || (provider == "http" && mode == "zero-empty-detail") {
                    stream = frames[0].to_string();
                    "application/json"
                } else {
                    if provider == "http" && mode != "zero-no-end" { stream.push_str("data: [DONE]\n\n"); }
                    "text/event-stream"
                };
                let calls = Arc::new(AtomicUsize::new(0));
                let observed = calls.clone();
                let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
                let origin = listener.local_addr()?;
                let router = Router::new().route(path, post(move |headers: HeaderMap| {
                    let stream = stream.clone();
                    observed.fetch_add(1, Ordering::SeqCst);
                    async move {
                        assert!(!headers.contains_key("authorization") && !headers.contains_key("x-api-key"));
                        ([(CONTENT_TYPE, content_type)], stream)
                    }
                }));
                let server = tokio::spawn(async move { axum::serve(listener, router).await });
                let (mac, trials) = configured(|cfg| cfg.llm.provider = provider.into()).await;
                let estimate = preview(&mac, &trials).await.ok().unwrap().0;
                let report = execute(&mac.st, &trials, approve(&estimate), |cfg, granted| {
                    assert!(granted.is_none());
                    let mut local = cfg.clone();
                    local.llm.base_url = format!("http://{origin}/v1");
                    let transport = llm::comparison_client(&local, None)?;
                    Ok(Arc::new(MeteredFixture(transport, spending::routes::provider(cfg))))
                }).await.ok().unwrap().0;
                server.abort();
                let current = &report["rows"][0]["current"];
                let day = spend_guardrails::report(&mac.st.app.store)?.utc;
                let bill = mac.st.app.store.spending_total("")?;
                assert_eq!(calls.load(Ordering::SeqCst), 1, "{provider}/{mode}");
                assert!(!report.to_string().contains("private thought"));
                assert!(report["rows"].as_array().unwrap().iter().all(|row| {
                    ["current", "candidate"].iter().all(|column| row[*column]["status"] == "untested")
                }), "{provider}/{mode}");
                if matches!(mode, "zero" | "zero-plain" | "zero-empty-detail" | "zero-plain-text" | "zero-detail-agrees" | "zero-detail-subset") {
                    assert_eq!(current["cost_usd"], 0.000007, "{provider}/{mode}");
                    assert_eq!(bill, (0.000007, 0), "{provider}/{mode}");
                    assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (1, 7, 0, 0.000007));
                    assert_eq!(mac.st.app.store.usage_per_model("")?, vec![("trial-old".into(), 7, 0, 1)]);
                } else if matches!(mode, "length" | "empty" | "positive-progress" | "positive-repeat" | "positive-input-repeat" | "positive-rise") {
                    if current["cost_usd"] != 0.000019 || bill != (0.000019, 0)
                        || (day.calls, day.tokens, day.unpriced_calls) != (1, 19, 0) {
                        differences.push((provider, mode, bill));
                    }
                } else if !current["cost_usd"].is_null() || bill != (0.00256, 1)
                    || (day.calls, day.tokens, day.unpriced_calls) != (1, 2560, 1) {
                    differences.push((provider, mode, bill));
                }
            }
        }
        assert!(differences.is_empty(), "{differences:?}");
        Ok(())
    }

    #[tokio::test]
    async fn a_provider_overrun_is_charged_once_and_stops_the_remaining_calls() {
        let (mac, trials) = fixture().await;
        let approval = preview(&mac, &trials).await.ok().unwrap().0;
        let actual = Usage { prompt_tokens: 5_000, completion_tokens: 100, ..Default::default() };
        let fake = Arc::new(Fake { usage: Some(actual), ..Default::default() });
        let report = execute(&mac.st, &trials, approve(&approval), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
        assert_eq!(fake.calls.lock().unwrap().len(), 1);
        assert_eq!(report["rows"][0]["current"]["cost_usd"], 0.0051);
        assert_eq!(report["rows"][0]["current"]["status"], "untested");
        assert_eq!(mac.st.app.store.spending_total("").unwrap(), (0.0051, 0));
    }

    #[tokio::test]
    async fn saved_choices_keep_distinct_labels_and_the_approved_port_without_private_details() {
        let (mac, trials) = fixture().await;
        let cfg = mac.st.app.cfg();
        for name in ["private@studio", "private@office"] {
            accounts::create(&cfg, &mac.st.app.store, &accounts::Draft {
                name: name.into(), provider: "http".into(), base_url: "http://127.0.0.1:11434/private/v1".into(),
                model: "trial-next".into(), ..Default::default()
            }).unwrap();
        }
        let choices = options(State(mac.st.clone()), None, HeaderMap::new()).await.ok().unwrap().0;
        let saved: Vec<_> = choices["candidates"].as_array().unwrap().iter()
            .filter(|choice| choice["id"].as_str().unwrap().starts_with("account:")).collect();
        assert_eq!(saved.len(), 2);
        assert_ne!(saved[0]["label"], saved[1]["label"]);
        for choice in saved {
            let label = choice["label"].as_str().unwrap();
            assert!(label.contains("127.0.0.1:11434"));
            assert!(!label.contains('@') && !label.contains("private"));
            let selected = Selection { candidate: choice["id"].as_str().unwrap().to_owned() };
            let estimate = quote(State(mac.st.clone()), Extension(trials.clone()), None, HeaderMap::new(), Json(selected)).await.ok().unwrap().0;
            assert_eq!(estimate["candidate"], label);
        }
        paid_text::assert_no_dispatch(&mac.st.app.store);
    }

    #[tokio::test]
    async fn a_changed_key_for_the_same_account_invalidates_the_trial() {
        let (mac, trials) = fixture().await;
        let store = &mac.st.app.store;
        let cfg = mac.st.app.cfg();
        let mut draft = accounts::Draft {
            name:"Second".into(), provider:"http".into(), base_url:"https://trial.invalid/v1".into(),
            model:"trial-next".into(), key:Some("fixture-alpha".into()), ..Default::default()
        };
        let account = accounts::create(&cfg, store, &draft).unwrap();
        let select = || Selection { candidate: format!("account:{}", account.id) };
        let estimate = quote(State(mac.st.clone()), Extension(trials.clone()), None, HeaderMap::new(), Json(select())).await.ok().unwrap().0;
        assert!(!estimate.to_string().contains("fixture-alpha"));
        draft.key = Some("fixture-beta".into());
        accounts::update(&cfg, store, &account.id, &draft).unwrap();
        assert!(matches!(execute(&mac.st, &trials, approve(&estimate), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        let second = quote(State(mac.st.clone()), Extension(trials.clone()), None, HeaderMap::new(), Json(select())).await.ok().unwrap().0;
        let fake = Arc::new(Fake::default());
        assert!(execute(&mac.st, &trials, approve(&second), |_, _| Ok(fake.clone())).await.is_ok());
        assert_eq!(store.spent("", Some(spending::HERON)).unwrap(), 0.00048);
        assert_eq!(store.spent("", Some(&format!("account:{}", account.id))).unwrap(), 0.00096);
    }

    #[tokio::test]
    async fn a_known_model_swap_blocks_consent_even_when_both_models_are_priced() {
        let (mac, trials) = fixture().await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        spending::routes::observe(&mac.st.app.store, "http:trial.invalid", "trial-next", "trial-old").unwrap();
        assert!(preview(&mac, &trials).await.is_err());
        assert!(execute(&mac.st, &trials, approve(&estimate), never).await.is_err());
    }

    #[tokio::test]
    async fn trial_choices_compare_the_models_the_adapter_will_send() {
        let qualified = "anthropic/claude-sonnet-5-6";
        let bare = "claude-sonnet-5-6";
        for (current, duplicate) in [(qualified, bare), (bare, qualified)] {
            let (mac, _) = configured(|cfg| {
                cfg.llm.provider = "anthropic".into();
                cfg.llm.model = current.into();
                cfg.llm.fast_model = duplicate.into();
                cfg.llm.deep_model = "anthropic/trial-next".into();
                cfg.llm.fallback_models = vec!["trial-next".into(), duplicate.into()];
            }).await;
            let choices = options(State(mac.st.clone()), None, HeaderMap::new()).await.ok().unwrap().0;
            assert_eq!(choices["candidates"].as_array().unwrap().len(), 1);
            assert_eq!(choices["candidates"][0]["id"], "model:anthropic/trial-next");
            assert!(prepare(&mac.st, &format!("model:{duplicate}")).is_err());
            assert!(prepare(&mac.st, "model:trial-next").is_err());
        }

        let (mac, _) = configured(|cfg| {
            cfg.llm.model = qualified.into();
            cfg.llm.fast_model = bare.into();
        }).await;
        let choices = options(State(mac.st.clone()), None, HeaderMap::new()).await.ok().unwrap().0;
        assert_eq!(choices["candidates"][0]["id"], format!("model:{bare}"));
    }

    #[tokio::test]
    async fn only_the_anthropic_adapter_strips_the_vendor_prefix() {
        for (provider, reported, ok) in [
            ("anthropic", "claude-sonnet-5-6", true),
            ("anthropic", "anthropic/claude-sonnet-5-6", false),
            ("http", "claude-sonnet-5-6", false),
            ("http", "anthropic/claude-sonnet-5-6", true),
        ] {
            let (mac, trials) = configured(|cfg| {
                cfg.llm.provider = provider.into();
                cfg.llm.model = "anthropic/claude-sonnet-5-6".into();
            }).await;
            let estimate = preview(&mac, &trials).await.ok().unwrap().0;
            let fake = Arc::new(Fake {
                provider: Some(format!("{provider}:trial.invalid")), identity: Some(reported.into()), ..Default::default()
            });
            let report = execute(&mac.st, &trials, approve(&estimate), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
            assert_eq!(report["rows"][0]["current"]["status"], if ok { "passed" } else { "untested" });
            assert_eq!(fake.calls.lock().unwrap().len(), if ok { 2 } else { 1 });
        }
    }

    #[derive(Default)]
    struct Deferred {
        started: tokio::sync::Notify,
        release: tokio::sync::Notify,
    }

    #[async_trait::async_trait]
    impl Llm for Deferred {
        async fn chat(&self, req: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
            self.started.notify_one();
            self.release.notified().await;
            Ok(ChatResponse {
                model: req.model.unwrap(),
                message: Message::assistant("B"),
                usage: Usage { prompt_tokens: 30, completion_tokens: 5, ..Default::default() },
            })
        }
        fn billed_model(&self) -> Option<&str> { Some("trial-old") }
        fn audit_identity(&self) -> (String, String) { ("http:trial.invalid".into(), String::new()) }
    }

    #[tokio::test]
    async fn a_live_rehearsal_conflict_does_not_spend_and_clears_after_settlement() {
        let (mac, trials) = fixture().await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let store = &mac.st.app.store;
        let audio = crate::server::live_practice::tests::reserve_audio(&mac.st).unwrap();
        assert!(matches!(execute(&mac.st, &trials, approve(&estimate), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        assert_eq!(store.spending_total("").unwrap(), (0.03, 1));
        assert!(store.usage_per_model("").unwrap().is_empty());
        audio();
        let fake = Arc::new(Fake::default());
        assert!(execute(&mac.st, &trials, approve(&estimate), |_, _| Ok(fake.clone())).await.is_ok());
        assert_eq!(fake.calls.lock().unwrap().len(), 8);
        assert_eq!(store.spending_total("").unwrap(), (0.01394, 0));
    }

    #[tokio::test]
    async fn a_delayed_call_holds_capacity_and_settles_once_after_disconnect() {
        let (mac, trials) = configured(|cfg| cfg.agent.daily_token_limit = 23_040).await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let peer = Arc::new(Deferred::default());
        let consent = TrialConsent { share_results: true, ..approve(&estimate) };
        let mut pending = Box::pin(execute(&mac.st, &trials, consent, |_, _| Ok(peer.clone())));
        tokio::select! {
            _ = &mut pending => panic!("a trial did not reach the provider"),
            _ = peer.started.notified() => {}
        }
        let store = &mac.st.app.store;
        assert_eq!(store.spent("", Some(spending::HERON)).unwrap(), 0.00256);
        let cfg = mac.st.app.cfg();
        let other = crate::server::paid_text::Quote::new(store, &cfg, "http:trial.invalid", 100,
            Usage { prompt_tokens: 21_000, completion_tokens: 1, ..Default::default() }).unwrap();
        let attempt = || store.with_conn(|db| {
            let tx = db.transaction()?;
            other.reserve(&tx, &cfg)?;
            Ok(())
        });
        assert!(attempt().is_err());
        drop(pending);
        let state = options(State(mac.st.clone()), None, HeaderMap::new()).await.ok().unwrap().0;
        assert_eq!(state["sharing"], false);
        assert!(execute(&mac.st, &trials, approve(&estimate), never).await.is_err());
        let retry = preview(&mac, &trials).await.ok().unwrap().0;
        assert!(matches!(execute(&mac.st, &trials, approve(&retry), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        assert!(crate::server::live_practice::tests::reserve_audio(&mac.st).is_err());
        assert_eq!(store.spending_total("").unwrap(), (0.00256, 1));
        peer.release.notify_one();
        tokio::time::timeout(Duration::from_secs(3), async {
            while store.spent("", None).unwrap() != 0.000035 {
                tokio::task::yield_now().await;
            }
        }).await.unwrap();
        assert!(attempt().is_ok());
        assert_eq!(store.usage_per_model("").unwrap(), vec![("trial-old".into(), 30, 5, 1)]);
        assert_eq!(store.spending_total("").unwrap(), (0.000035, 0));
        assert_eq!(spend_guardrails::report(store).unwrap().utc.calls, 1);
        let fake = Arc::new(Fake::default());
        assert!(execute(&mac.st, &trials, approve(&retry), |_, _| Ok(fake.clone())).await.is_ok());
        assert_eq!(fake.calls.lock().unwrap().len(), 8);
    }

    #[tokio::test]
    async fn mixed_trials_scope_dollar_caps_by_account_and_count_all_tokens() -> Result<()> {
        let loopback = "http://127.0.0.1:11434/v1";
        for local_current in [false, true] {
            let (mac, trials) = configured(|cfg| {
                if local_current { cfg.llm.base_url = loopback.into(); }
            }).await;
            let store = &mac.st.app.store;
            let account = accounts::create(&mac.st.app.cfg(), store, &accounts::Draft {
                name: "Second".into(), provider: "http".into(), model: "trial-next".into(),
                base_url: if local_current { "https://trial.invalid/v1".into() } else { loopback.into() },
                key: local_current.then(|| "fixture-alpha".into()), ..Default::default()
            })?;
            let saved = format!("account:{}", account.id);
            let (local, paid) = if local_current { (spending::HERON, saved.as_str()) } else { (saved.as_str(), spending::HERON) };
            let preview = || quote(State(mac.st.clone()), Extension(trials.clone()), None, HeaderMap::new(),
                Json(Selection { candidate: saved.clone() }));
            let monthly = |bot: &str, limit| spending::change(store, spending::Change {
                bots: [(bot.to_owned(), limit)].into(), ..Default::default()
            });
            let daily = |bot: &str, usd, tokens| {
                let mut caps = spend_guardrails::GuardrailConfig::default();
                caps.bots.insert(bot.to_owned(), spend_guardrails::SoftCap { usd, tokens: Some(tokens) });
                spend_guardrails::save_config(store, caps)
            };
            let estimate = preview().await.ok().unwrap().0;
            assert_eq!(estimate["estimated_usd"], if local_current { 0.02048 } else { 0.01024 });
            for (bot, allowed) in [(local, true), (paid, false)] {
                monthly(bot, Some(0.0))?;
                assert_eq!(preview().await.is_ok(), allowed, "monthly {bot}");
                monthly(bot, None)?;
                daily(bot, Some(0.0), 10_240)?;
                assert_eq!(preview().await.is_ok(), allowed, "daily {bot}");
                daily(bot, None, 10_239)?;
                assert!(preview().await.is_err(), "tokens {bot}");
                spend_guardrails::save_config(store, Default::default())?;
            }
            paid_text::assert_no_dispatch(store);
        }
        Ok(())
    }

    #[tokio::test]
    async fn only_local_trials_can_run_past_dollar_limits_and_unpriced_calls() -> Result<()> {
        for (limit, priced) in [(0.0, true), (0.000008, true), (1.0, false)] {
            let (mac, trials) = configured(|cfg| cfg.llm.base_url = "http://127.0.0.1:11434/v1".into()).await;
            let store = &mac.st.app.store;
            prices(store, 0);
            spending::change(store, spending::Change { day: Some(Some(0.0)), ..Default::default() })?;
            assert!(preview(&mac, &trials).await.is_ok());
            spending::change(store, spending::Change { day: Some(None), ..Default::default() })?;
            let prior = ChatResponse {
                model: "trial-old".into(), message: Message::assistant(""),
                usage: Usage { prompt_tokens: 7, completion_tokens: 1, ..Default::default() },
            };
            let charge = spend_guardrails::note_unanswered(store, "http:trial.invalid", "trial-old", &prior, priced)?;
            assert_eq!(charge, priced.then_some(8));
            let debt = if priced { (0.000008, 0) } else { (0.0, 1) };
            assert_eq!(store.spending_total("")?, debt);
            let (mut mixed, [_, mut remote]) = prepare(&mac.st, "model:trial-next").ok().unwrap();
            remote.cfg.llm.base_url = "https://trial.invalid/v1".into();
            mixed.offers[1] = remote.offer(store).ok().unwrap();
            assert_eq!(mixed.offers[1].quote.hold_usd(), 0.0);
            assert!(mixed.budget(&mac.st, [4, 4]).is_ok());

            let mut caps = spend_guardrails::GuardrailConfig::default();
            caps.bots.insert(spending::HERON.into(), spend_guardrails::SoftCap { usd: Some(0.0), tokens: None });
            spend_guardrails::save_config(store, caps.clone())?;
            assert!(mixed.budget(&mac.st, [4, 0]).is_ok());
            assert!(mixed.budget(&mac.st, [4, 4]).is_err());
            mixed.offers.swap(0, 1);
            assert!(mixed.budget(&mac.st, [4, 4]).is_err());
            mixed.offers.swap(0, 1);
            caps.global.usd = Some(limit);
            caps.global.tokens = Some(20_488);
            caps.bots.insert(spending::HERON.into(), caps.global.clone());
            spend_guardrails::save_config(store, caps.clone())?;
            assert!(mixed.budget(&mac.st, [4, 4]).is_err());
            assert!(preview(&mac, &trials).await.is_ok());
            spending::change(store, spending::Change {
                day: Some(Some(limit)), month: Some(Some(limit)),
                bots: [(spending::HERON.into(), Some(limit))].into(), ..Default::default()
            })?;
            caps.bots.get_mut(spending::HERON).unwrap().tokens = Some(20_487);
            spend_guardrails::save_config(store, caps.clone())?;
            assert!(preview(&mac, &trials).await.is_err());
            caps.bots.clear();
            caps.global.usd = None;
            spend_guardrails::save_config(store, caps)?;
            assert!(mixed.budget(&mac.st, [4, 4]).is_err());
            let plan = preview(&mac, &trials).await.ok().unwrap().0;
            assert_eq!(plan["estimated_usd"], 0.0);
            let fake = Arc::new(Fake { provider: Some("http:127.0.0.1".into()), ..Default::default() });
            let report = execute(&mac.st, &trials, approve(&plan), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
            assert_eq!(fake.calls.lock().unwrap().len(), 8);
            assert_eq!(report["rows"][3]["candidate"]["cost_usd"], 0.0);
            assert_eq!(store.spending_total("")?, debt);
            let day = spend_guardrails::report(store)?.utc;
            assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (9, 968, debt.1, debt.0));
            assert!(preview(&mac, &trials).await.is_err());
        }
        Ok(())
    }

    #[tokio::test]
    async fn missing_local_usage_holds_tokens_without_blocking_dollar_caps() {
        let (mac, trials) = configured(|cfg| cfg.llm.base_url = "http://127.0.0.1:11434/v1".into()).await;
        let store = &mac.st.app.store;
        spending::change(store, spending::Change {
            day: Some(Some(0.01)), month: Some(Some(0.01)), ..Default::default()
        }).unwrap();
        let mut limits = spend_guardrails::GuardrailConfig::default();
        limits.global.usd = Some(0.01);
        spend_guardrails::save_config(store, limits.clone()).unwrap();
        let plan = preview(&mac, &trials).await.ok().unwrap().0;
        assert_eq!(plan["estimated_usd"], 0.0);
        let client = |fail_at| Arc::new(Fake {
            provider: Some("http:127.0.0.1".into()), fail_at, ..Default::default()
        });
        let interrupted = client(Some(1));
        let report = execute(&mac.st, &trials, approve(&plan), |_, _| Ok(interrupted.clone())).await.ok().unwrap().0;
        assert_eq!(interrupted.calls.lock().unwrap().len(), 1);
        let result = &report["rows"][0]["current"];
        assert_eq!(result["status"], "untested");
        assert!(result["cost_usd"].is_null());
        let day = spend_guardrails::report(store).unwrap().utc;
        assert_eq!((day.calls, day.tokens), (1, 2560));
        assert_eq!((day.unpriced_calls, day.usd), (0, 0.0));
        assert_eq!(store.spending_total("").unwrap(), (0.0, 0));
        assert_eq!(store.usage_per_model("").unwrap(), vec![("trial-old".into(), 512, 2048, 1)]);

        limits.global.tokens = Some(23_039);
        spend_guardrails::save_config(store, limits.clone()).unwrap();
        assert!(preview(&mac, &trials).await.is_err());
        limits.global.tokens = Some(23_040);
        spend_guardrails::save_config(store, limits).unwrap();
        let fresh = preview(&mac, &trials).await.ok().unwrap().0;
        let next = client(None);
        let report = execute(&mac.st, &trials, approve(&fresh), |_, _| Ok(next.clone())).await.ok().unwrap().0;
        assert_eq!(next.calls.lock().unwrap().len(), 8);
        assert_eq!(report["rows"][0]["current"]["cost_usd"], 0.0);
        assert_eq!(store.spending_total("").unwrap(), (0.0, 0));
        let day = spend_guardrails::report(store).unwrap().utc;
        assert_eq!((day.calls, day.tokens, day.unpriced_calls, day.usd), (9, 3520, 0, 0.0));
    }

    #[tokio::test]
    async fn a_missing_counter_never_scores_or_reuses_the_reserved_allowance() {
        for usage in [
            Usage::default(),
            Usage { prompt_tokens: 10, ..Default::default() },
            Usage { completion_tokens: 8, ..Default::default() },
        ] {
            let (mac, trials) = fixture().await;
            let estimate = preview(&mac, &trials).await.ok().unwrap().0;
            let fake = Arc::new(Fake { usage: Some(usage), ..Default::default() });
            let report = execute(&mac.st, &trials, approve(&estimate), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
            assert_eq!(report["rows"][0]["current"]["status"], "untested");
            assert!(report["rows"][0]["current"]["cost_usd"].is_null());
            assert_eq!(fake.calls.lock().unwrap().len(), 1);
            let store = &mac.st.app.store;
            assert_eq!(store.spending_total("").unwrap(), (0.00256, 1));
            assert_eq!(store.usage_per_model("").unwrap(), vec![("trial-old".into(), 512, 2048, 1)]);
            let report = spend_guardrails::report(store).unwrap();
            assert_eq!((report.utc.calls, report.utc.unpriced_calls), (1, 1));
            spending::change(store, spending::Change { day:Some(Some(1.0)), ..Default::default() }).unwrap();
            assert!(preview(&mac, &trials).await.is_err());
        }
    }

    #[tokio::test]
    async fn missing_or_different_identity_stops_before_the_second_call() {
        for model in ["", "[unrecognized model]", "trial-other"] {
            let (mac, trials) = fixture().await;
            let estimate = preview(&mac, &trials).await.ok().unwrap().0;
            let fake = Arc::new(Fake { identity: Some(model.to_string()), ..Default::default() });
            let result = execute(&mac.st, &trials, approve(&estimate), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
            assert_eq!(fake.calls.lock().unwrap().len(), 1);
            assert!(result["rows"].as_array().unwrap().iter().all(|row| ["current", "candidate"].iter().all(|side|
                row[*side]["status"] == "untested" && row[*side]["cost_usd"].is_null()
            )));
            assert_eq!(mac.st.app.cfg().llm.model, "trial-old");
            assert_eq!(spend_guardrails::report(&mac.st.app.store).unwrap().utc.calls, 1);
        }
    }

    #[tokio::test]
    async fn stale_rates_and_either_cap_stop_before_the_first_request() {
        let (mac, trials) = fixture().await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let store = &mac.st.app.store;
        prices(store, 3);
        assert!(matches!(execute(&mac.st, &trials, approve(&estimate), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        let second = preview(&mac, &trials).await.ok().unwrap().0;
        let cap = spending::Change { day: Some(Some(0.03)), ..Default::default() };
        spending::change(store, cap).unwrap();
        assert!(execute(&mac.st, &trials, approve(&second), never).await.is_err());
        spending::change(store, spending::Change { day: Some(None), ..Default::default() }).unwrap();
        let mut config = spend_guardrails::GuardrailConfig::default();
        config.global.tokens = Some(20_000);
        spend_guardrails::save_config(store, config).unwrap();
        assert!(preview(&mac, &trials).await.is_err());
        assert_eq!(spend_guardrails::report(store).unwrap().utc.calls, 0);
    }

    #[tokio::test]
    async fn unchanged_total_with_different_rates_requires_new_consent() {
        let (mac, trials) = fixture().await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let patch = json!({"prices":{"trial-next":{"input":6,"output":1}}});
        spending::change(&mac.st.app.store, serde_json::from_value(patch).unwrap()).unwrap();
        assert!(matches!(execute(&mac.st, &trials, approve(&estimate), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        let revised = preview(&mac, &trials).await.ok().unwrap().0;
        assert_eq!(estimate["estimated_usd"], revised["estimated_usd"]);
    }

    #[tokio::test]
    async fn superseded_and_expired_estimates_cannot_spend() {
        let (mac, trials) = fixture().await;
        let first = preview(&mac, &trials).await.ok().unwrap().0;
        let second = preview(&mac, &trials).await.ok().unwrap().0;
        assert!(matches!(execute(&mac.st, &trials, approve(&first), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        trials.ticket.lock().unwrap().as_mut().unwrap().1 = Instant::now() - TTL;
        assert!(matches!(execute(&mac.st, &trials, approve(&second), never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        let unknown = json!({"prices":{"trial-next":null}});
        spending::change(&mac.st.app.store, serde_json::from_value(unknown).unwrap()).unwrap();
        assert!(preview(&mac, &trials).await.is_err());
    }

    #[tokio::test]
    async fn interrupted_pack_preserves_missing_rows_and_hides_provider_errors() {
        let (mac, trials) = fixture().await;
        let estimate = preview(&mac, &trials).await.ok().unwrap().0;
        let fake = Arc::new(Fake { fail_at: Some(2), ..Default::default() });
        let report = execute(&mac.st, &trials, approve(&estimate), |_, _| Ok(fake.clone())).await.ok().unwrap().0;
        assert_eq!(report["rows"][0]["current"]["status"], "passed");
        assert_eq!(report["rows"][0]["candidate"]["status"], "untested");
        assert_eq!(report["rows"][3]["current"]["status"], "untested");
        assert!(report["rows"][3]["candidate"]["latency_ms"].is_null());
        assert!(report["rows"][0]["candidate"]["cost_usd"].is_null());
        assert!(!report.to_string().contains("private provider"));
        assert_eq!(fake.calls.lock().unwrap().len(), 2);
        assert_eq!(mac.st.app.cfg().llm.model, "trial-old");
    }

    #[tokio::test]
    async fn paired_report_requires_opt_in_expires_and_omits_model_identity() {
        let (mac, trials) = fixture().await;
        let phone = mac.pair().await;
        let route = "/evals/model-trial/latest";
        let first = preview(&mac, &trials).await.ok().unwrap().0;
        let fake = Arc::new(Fake::default());
        assert!(execute(&mac.st, &trials, approve(&first), |_, _| Ok(fake.clone())).await.is_ok());
        assert_eq!(phone.send("GET", route, Value::Null).await.status().as_u16(), 404);
        let second = preview(&mac, &trials).await.ok().unwrap().0;
        let fake = Arc::new(Fake::default());
        let consent = TrialConsent { share_results: true, ..approve(&second) };
        assert!(execute(&mac.st, &trials, consent, |_, _| Ok(fake.clone())).await.is_ok());
        let report = phone.json("GET", route, Value::Null).await;
        assert_eq!(report["current"], "Current");
        assert_eq!(report["rows"][0]["candidate"]["status"], "failed");
        assert!(!report.to_string().contains("trial-"));
        assert!(!report.to_string().contains("trial.invalid"));
        {
            let mut share = shared(&mac.st);
            let ShareState::Ready(created, _) = &mut share.state else { panic!("expected an active share") };
            *created = Instant::now() - TTL;
        }
        assert_eq!(phone.send("GET", route, Value::Null).await.status().as_u16(), 404);
    }

    #[tokio::test]
    async fn revocation_before_dispatch_invalidates_a_shared_ticket_before_any_charge() {
        let (mac, trials) = fixture().await;
        let first = preview(&mac, &trials).await.ok().unwrap().0;
        let consent = TrialConsent { share_results: true, ..approve(&first) };
        assert!(revoke(State(mac.st.clone()), None, HeaderMap::new()).await.is_ok());
        assert!(matches!(execute(&mac.st, &trials, consent, never).await, Err(ApiError(StatusCode::CONFLICT, _))));
        assert!(shared(&mac.st).visible().is_none());
        shared(&mac.st).state = ShareState::Preparing;
        let active = options(State(mac.st.clone()), None, HeaderMap::new()).await.ok().unwrap().0;
        assert_eq!(active["sharing"], true);
        assert!(revoke(State(mac.st.clone()), None, HeaderMap::new()).await.is_ok());
        shared(&mac.st).publish(&[]);
        assert!(shared(&mac.st).visible().is_none());
    }

    #[tokio::test]
    async fn only_the_mac_can_end_a_share_and_late_results_cannot_restart_it() {
        let (mac, _) = fixture().await;
        let phone = mac.pair().await;
        let route = "/evals/model-trial/latest";
        shared(&mac.st).state = ShareState::Preparing;
        assert_eq!(phone.send("GET", route, Value::Null).await.status().as_u16(), 404);
        shared(&mac.st).publish(&[]);
        let mut headers = HeaderMap::new();
        headers.insert(header::ORIGIN, "http://localhost".parse().unwrap());
        assert!(matches!(revoke(State(mac.st.clone()), None, headers).await, Err(ApiError(StatusCode::FORBIDDEN, _))));
        assert_eq!(phone.send("GET", route, Value::Null).await.status().as_u16(), 200);
        for _ in 0..2 {
            assert!(revoke(State(mac.st.clone()), None, HeaderMap::new()).await.is_ok());
            assert_eq!(phone.send("GET", route, Value::Null).await.status().as_u16(), 404);
        }
        shared(&mac.st).state = ShareState::Preparing;
        assert!(revoke(State(mac.st.clone()), None, HeaderMap::new()).await.is_ok());
        shared(&mac.st).publish(&[]);
        assert_eq!(phone.send("GET", route, Value::Null).await.status().as_u16(), 404);
    }

    #[tokio::test]
    async fn browser_and_paired_phone_cannot_authorize_model_trials() {
        let (mac, trials) = fixture().await;
        let mut headers = HeaderMap::new();
        headers.insert(header::ORIGIN, "http://localhost".parse().unwrap());
        let approval = TrialConsent { quote: "made-up".into(), consent: true, share_results: false };
        let response = run(State(mac.st.clone()), Extension(trials), None, headers, Json(approval)).await;
        assert!(matches!(response, Err(ApiError(StatusCode::FORBIDDEN, _))));
        let phone = mac.pair().await;
        for route in ["/evals/model-trial/quote", "/evals/model-trial/run", "/evals/model-trial/revoke"] {
            let status = phone.send("POST", route, json!({"consent":true})).await.status();
            assert!(matches!(status.as_u16(), 404 | 405));
        }
    }
}

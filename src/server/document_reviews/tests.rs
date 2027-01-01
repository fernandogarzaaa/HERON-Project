use super::*;

fn setup() -> (Store, Config, Document) {
    let store = Store::in_memory().unwrap();
    crate::risk_notice::accept_current(&store).unwrap();
    let mut cfg = Config::default();
    cfg.llm.provider = "http".into();
    cfg.llm.base_url = "https://api.openai.com/v1".into();
    cfg.llm.model = "gpt-6-luna".into();
    cfg.llm.max_tokens = 1536;
    cfg.agent.daily_token_limit = 0;
    cfg.agent.monthly_token_limit = 0;
    let doc = Document { text:"Synthetic water use report, page one.".into(), nonurgent:true, strict_retention:false, reviewed:true };
    (store, cfg, doc)
}

fn approval(store: &Store, cfg: &Config, doc: &Document) -> Approval {
    Approval {
        expires: now_ts()+300,
        fingerprint: fingerprint(cfg, "fixture", doc, &options(store, cfg, doc).unwrap()).unwrap(),
    }
}

fn response(status: &str) -> Value {
    json!({
        "object":"response","id":"resp_test","model":"gpt-6-luna","status":status,
        "usage":{"input_tokens":1000,"output_tokens":200},
        "output":[{"type":"message","role":"assistant","status":"completed","content":[{"type":"output_text","text":"Check the dates."}]}]
    })
}

#[test]
fn only_verified_nonurgent_documents_get_discount_options() {
    let (store, mut cfg, mut doc) = setup();
    let choices = options(&store, &cfg, &doc).unwrap();
    assert_eq!(choices.iter().map(|o| o.discount).collect::<Vec<_>>(), vec![0,30,40]);
    assert!(choices[0].estimate_usd > choices[1].estimate_usd && choices[1].estimate_usd > choices[2].estimate_usd);
    let body = |w| serde_json::from_slice::<Value>(&provider::body(&cfg, w, &doc).unwrap()).unwrap();
    let normal = body(Window::Standard);
    assert_eq!(normal["store"], false);
    assert_eq!(normal["service_tier"], "default");
    assert!(normal.get("background").is_none());
    assert!(normal.get("background_options").is_none());
    assert_eq!(normal["prompt_cache_options"]["mode"], "explicit");
    let delayed = body(Window::Eight);
    assert_eq!(delayed["background"], true);
    assert_eq!(delayed["background_options"], json!({"completion_window":"8h"}));
    assert!(delayed.get("tools").is_none());
    doc.strict_retention = true;
    assert_eq!(options(&store, &cfg, &doc).unwrap().len(), 1);
    assert!(provider::body(&cfg, Window::Two, &doc).is_err());
    doc.strict_retention = false;
    doc.nonurgent = false;
    assert_eq!(options(&store, &cfg, &doc).unwrap().len(), 1);
    doc.nonurgent = true;
    cfg.llm.model = "gpt-6-luna-preview".into();
    assert!(options(&store, &cfg, &doc).unwrap().is_empty());
    cfg.llm.model = "gpt-6-luna".into();
    cfg.llm.base_url = "https://api.openai.com.example/v1".into();
    assert!(options(&store, &cfg, &doc).unwrap().is_empty());
    doc.reviewed = false;
    assert!(options(&store, &cfg, &doc).is_err());
    doc.reviewed = true;
    doc.text = "Write to reader@example.com".into();
    assert!(options(&store, &cfg, &doc).is_err());
}

#[test]
fn storage_consent_content_prices_and_current_limits_are_rechecked_at_submit() {
    let (store, cfg, doc) = setup();
    let mut receipt = approval(&store, &cfg, &doc);
    let mut request = Submit { document:doc, check:"fixture".into(), window:Window::Two, storage_ok:false };
    let permitted = |request:&Submit, receipt:&Approval| review(&store, &cfg, "fixture", request, receipt).is_ok();
    assert!(!permitted(&request, &receipt));
    request.storage_ok = true;
    assert!(permitted(&request, &receipt));
    assert!(review(&store,&cfg,"changed",&request,&receipt).is_err());
    request.document.text.push('!');
    assert!(!permitted(&request, &receipt));
    request.document.text.pop();
    store.kv_set("spending_limits",r#"{"month":0.000001}"#).unwrap();
    assert!(!permitted(&request, &receipt));
    store.kv_set("spending_limits","{}").unwrap();
    receipt.expires = now_ts();
    assert!(!permitted(&request, &receipt));
    store.kv_set("spending_prices",r#"{"gpt-6-luna":{"input":2.0,"output":9.0}}"#).unwrap();
    assert_eq!(options(&store, &cfg, &request.document).unwrap().len(), 1);
}

#[tokio::test]
async fn local_refusals_leave_the_document_retryable_and_only_one_retry_can_send() {
    let (store, cfg, doc) = setup();
    let client = paid_text::client(600).await.unwrap();
    let input = Submit { document: doc, check: "local".into(), window: Window::Two, storage_ok: true };
    let initial = approval(&store, &cfg, &input.document);
    let attempt = |cfg: &Config, key: &str, approved: &Approval| claim_request(&store, cfg, key, &input, approved, &client);
    let mut changed = cfg.clone();
    changed.llm.model = "gpt-6.1-terra".into();
    assert!(attempt(&changed, "fixture", &initial).is_err());
    assert!(attempt(&cfg, "rotated", &initial).is_err());
    if crate::risk_notice::required() {
        crate::risk_notice::revoke(&store);
        assert!(attempt(&cfg, "fixture", &initial).is_err());
        crate::risk_notice::accept_current(&store).unwrap();
    }
    assert!(load(&store, &input.document.id()).unwrap().is_none());
    paid_text::assert_no_dispatch(&store);

    let fresh = approval(&store, &cfg, &input.document);
    let (job, request) = attempt(&cfg, "fixture", &fresh).unwrap();
    assert!(request.is_some());
    let (duplicate, retry) = attempt(&cfg, "fixture", &fresh).unwrap();
    assert!(retry.is_none());
    assert_eq!(duplicate.public(), job.public());
    assert_eq!(job.public()["status"], "unconfirmed");
    assert_eq!(store.usage_per_model("").unwrap()[0].3, 1);
    assert_eq!(store.spent("", None).unwrap(), job.public()["reserved_usd"].as_f64().unwrap());
}

#[tokio::test]
async fn an_invalid_review_header_leaves_no_receipt_or_charge() {
    let (store, cfg, doc) = setup();
    let client = paid_text::client(600).await.unwrap();
    let key = "fixture\ninvalid-header";
    let approved = Approval {
        expires: now_ts() + 300,
        fingerprint: fingerprint(&cfg, key, &doc, &options(&store, &cfg, &doc).unwrap()).unwrap(),
    };
    let input = Submit { document: doc, check: "local".into(), window: Window::Standard, storage_ok: false };
    let err = claim_request(&store, &cfg, key, &input, &approved, &client).err().unwrap();
    assert!(err.to_string().contains("No request was sent"));
    assert!(!format!("{err:#}").contains("invalid-header"));
    assert!(load(&store, &input.document.id()).unwrap().is_none());
    paid_text::assert_no_dispatch(&store);
}

fn assert_stale_review_cannot_reserve(change: impl FnOnce(&Store, &Config)) {
    let (store, cfg, doc) = setup();
    let approved = approval(&store, &cfg, &doc);
    let input = Submit { document: doc, check: "fixture".into(), window: Window::Two, storage_ok: true };
    let plan = review(&store, &cfg, "fixture", &input, &approved).unwrap();
    change(&store, &cfg);
    assert!(claim(&store, &cfg, "fixture", &input.document, input.window, &plan).is_err());
    assert!(load(&store, &input.document.id()).unwrap().is_none());
    paid_text::assert_no_dispatch(&store);
}

#[test]
fn a_model_report_after_review_invalidates_the_claim() {
    assert_stale_review_cannot_reserve(|store, cfg| {
        crate::spending::routes::observe(store, PROVIDER, &cfg.llm.model, "gpt-6.1-terra").unwrap();
    });
}

#[test]
fn a_price_change_after_review_invalidates_the_claim() {
    assert_stale_review_cannot_reserve(|store, _| {
        store.kv_set("spending_prices", r#"{"gpt-6-luna":{"input":2,"output":9}}"#).unwrap();
    });
}

#[test]
fn a_daily_rate_change_after_review_invalidates_the_claim() {
    assert_stale_review_cannot_reserve(|store, cfg| {
        let rate = crate::spend_guardrails::TokenPrice { input: 3.0, output: 5.0 };
        crate::spend_guardrails::save_price(store, &cfg.llm.model, Some(rate)).unwrap();
    });
}

#[test]
fn a_dated_openai_snapshot_preserves_the_review_and_its_original_receipt() {
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    crate::spending::routes::observe(&store, PROVIDER, &cfg.llm.model, "gpt-6-luna-2026-10-08").unwrap();
    let reserve = || claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    let (job, submitted) = reserve();
    assert!(submitted);
    store.kv_set("spending_prices", r#"{"gpt-6-luna":{"input":2,"output":9}}"#).unwrap();
    assert!(!reserve().1);
    let saved = save(&store, job, &response("completed")).unwrap();
    assert_eq!(saved["charged_usd"], 0.0002);
    assert_eq!(store.usage_per_model("").unwrap()[0].3, 1);
}

#[test]
fn restarted_service_polls_saved_id_and_never_repeats_submission_or_settlement() {
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[2].quote;
    let (job, submitted) = claim(&store, &cfg, "fixture", &doc, Window::Eight, plan).unwrap();
    assert!(submitted);
    let waiting = save(&store, job, &response("queued")).unwrap();
    assert_eq!(waiting["status"],"queued");
    assert!(!waiting.to_string().contains("resp_test"));
    let saved = store.kv_read(&format!("{PREFIX}{}", doc.id())).unwrap().unwrap();
    assert!(!saved.contains("fixture") && !saved.contains(&doc.text));
    let pending = load(&store, &doc.id()).unwrap().unwrap();
    assert!(pending.check_account(&cfg, "other").is_err());
    assert!(pending.check_account(&cfg, "fixture").is_ok());
    assert!(matches!(&pending.state, ReviewState::Waiting { response_id, .. } if response_id=="resp_test"));
    assert!(!claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap().1);
    let mut wrong = response("completed");
    wrong["id"] = json!("resp_different");
    assert!(save(&store, pending, &wrong).is_err());
    let first = load(&store, &doc.id()).unwrap().unwrap();
    let second = load(&store, &doc.id()).unwrap().unwrap();
    let final_result = save(&store, first, &response("completed")).unwrap();
    assert_eq!(final_result["text"],"Check the dates.");
    assert_eq!(final_result,save(&store, second, &response("completed")).unwrap());
    assert_eq!(store.usage_per_model("").unwrap(), vec![(cfg.llm.model.clone(),1000,200,1)]);
    assert_eq!(store.spent("",None).unwrap(),0.000120);
    assert!(!claim(&store, &cfg, "fixture", &doc, Window::Eight, plan).unwrap().1);
}

#[cfg(target_os = "macos")]
#[test]
fn revoked_notice_after_approval_rolls_back_the_claim_and_all_accounting() {
    let (store, cfg, doc) = setup();
    let approved = approval(&store, &cfg, &doc);
    let input = Submit { document: doc, check: "local".into(), window: Window::Two, storage_ok: true };
    let quote = review(&store, &cfg, "fixture", &input, &approved).unwrap();
    let reserve = || claim(&store, &cfg, "fixture", &input.document, input.window, &quote);

    crate::risk_notice::revoke(&store);
    let err = reserve().err().unwrap();
    assert!(err.is::<crate::risk_notice::RiskNoticeNotAccepted>());
    assert!(load(&store, &input.document.id()).unwrap().is_none());
    paid_text::assert_no_dispatch(&store);

    crate::risk_notice::accept_current(&store).unwrap();
    assert!(reserve().unwrap().1);
    assert!(!reserve().unwrap().1);
    assert_eq!(store.spent("", None).unwrap(), quote.hold_usd());
}

#[tokio::test]
async fn a_review_survives_a_process_restart_without_resubmission_or_a_second_charge() -> Result<()> {
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Duration;

    const CHILD: &str = "HERON_TEST_QUEUED_REVIEW_PORT";
    const EXACT: &str = "server::document_reviews::tests::a_review_survives_a_process_restart_without_resubmission_or_a_second_charge";

    fn open(home: &std::path::Path) -> Result<Store> {
        let home = dunce::canonicalize(home)?;
        assert!(crate::test_isolation::is_temporary(&home));
        assert!(home.file_name().unwrap().to_string_lossy().starts_with("queued-review-"));
        crate::config::test_vault::enroll(&home);
        crate::config::test_vault::write(&home, "heron_db_key", &"19".repeat(32)).unwrap();
        Store::open(&home.join("heron.db"))
    }

    async fn dispatch(store: &Store, client: &reqwest::Client, mut request: reqwest::Request, port: u16) -> Result<Value> {
        let path = request.url().path();
        assert_eq!(request.url().host_str(), Some("api.openai.com"));
        let local = format!("http://127.0.0.1:{port}{path}").parse()?;
        *request.url_mut() = local;
        provider::send(store, client, request).await
    }

    let (_, cfg, doc) = setup();
    let input = Submit { document: doc, check: "local".into(), window: Window::Eight, storage_ok: true };
    let client = reqwest::Client::builder().no_proxy().redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(10)).build()?;
    let attempt = |store: &Store| {
        let approved = approval(store, &cfg, &input.document);
        claim_request(store, &cfg, "fixture", &input, &approved, &client)
    };
    let id = input.document.id();
    if let Ok(port) = std::env::var(CHILD) {
        let store = open(&std::env::current_dir()?)?;
        crate::risk_notice::accept_current(&store)?;
        let (job, request) = attempt(&store)?;
        let raw = dispatch(&store, &client, request.expect("first submission"), port.parse()?).await?;
        assert_eq!(save(&store, job, &raw)?["status"], "queued");
        let stored = store.kv_read(&format!("{PREFIX}{id}"))?.unwrap();
        assert!(crate::fieldcrypt::is_sealed(&stored));
        return Ok(());
    }

    let home = tempfile::Builder::new().prefix("queued-review-").tempdir()?;
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await?;
    let port = listener.local_addr()?.port();
    let counts = Arc::new([AtomicUsize::new(0), AtomicUsize::new(0)]);
    let posts = counts.clone();
    let gets = counts.clone();
    let router = axum::Router::new()
        .route("/v1/responses", axum::routing::post(move |Json(body): Json<Value>| async move {
            posts[0].fetch_add(1, Ordering::SeqCst);
            assert_eq!(body["background_options"]["completion_window"], "8h");
            assert_eq!(body["store"], false);
            Json(response("queued"))
        }))
        .route("/v1/responses/resp_test", axum::routing::get(move || async move {
            gets[1].fetch_add(1, Ordering::SeqCst);
            Json(response("completed"))
        }));
    let server = tokio::spawn(async move { axum::serve(listener, router).await });
    let mut child = tokio::process::Command::new(std::env::current_exe()?);
    child.args(["--exact", EXACT, "--test-threads=1"]).current_dir(home.path())
        .env(CHILD, port.to_string()).env("HERON_TEST_ISOLATION", "1")
        .env_remove("OPENROUTER_API_KEY").env_remove("TYPESAFE_API_KEY").kill_on_drop(true);
    let output = tokio::time::timeout(Duration::from_secs(30), child.output()).await??;
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stdout));
    assert_eq!(counts[0].load(Ordering::SeqCst), 1);
    let store = open(home.path())?;
    let job = load(&store, &id)?.unwrap();
    job.check_account(&cfg, "fixture")?;
    assert!(job.check_account(&cfg, "not-the-same-account").is_err());
    let ReviewState::Waiting { response_id, .. } = &job.state else { panic!("missing queued receipt") };
    assert_eq!(response_id, "resp_test");
    let (duplicate, resubmit) = attempt(&store)?;
    assert!(resubmit.is_none());
    let poll = provider::prepare(&client, "fixture", provider::Action::Poll(response_id))?;
    let raw = dispatch(&store, &client, poll, port).await?;
    let final_result = save(&store, job, &raw)?;
    assert_eq!(final_result["text"], "Check the dates.");
    assert_eq!(final_result, save(&store, duplicate, &raw)?);
    drop(store);
    let store = open(home.path())?;
    assert_eq!(load(&store, &id)?.unwrap().public(), final_result);
    assert_eq!(store.kv_with_prefix(PREFIX)?.len(), 1);
    assert!(attempt(&store)?.1.is_none());
    let events: (i64, i64) = store.with_conn(|db| {
        Ok(db.query_row("SELECT count(*),sum(status='ok') FROM spend_events", [], |r| Ok((r.get(0)?, r.get(1)?)))?)
    })?;
    assert_eq!(events, (1, 1));
    assert_eq!(store.usage_per_model("")?, vec![(cfg.llm.model.clone(), 1000, 200, 1)]);
    assert_eq!(store.spent("", None)?, 0.000120);
    assert_eq!(counts.each_ref().map(|c| c.load(Ordering::SeqCst)), [1, 1]);
    server.abort();
    Ok(())
}

#[test]
fn simultaneous_submits_and_a_lost_receipt_leave_only_one_hold() {
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[1].quote;
    let submits = std::thread::scope(|scope| {
        let mut workers = vec![];
        for _ in 0..5 {
            workers.push(scope.spawn(|| claim(&store,&cfg,"fixture",&doc,Window::Two,plan).unwrap().1));
        }
        workers.into_iter().map(|w| w.join().unwrap()).filter(|first| *first).count()
    });
    assert_eq!(submits,1);
    let after_restart = load(&store, &doc.id()).unwrap().unwrap();
    assert_eq!(after_restart.public()["status"],"unconfirmed");
    assert!(!claim(&store, &cfg, "fixture", &doc, Window::Two, plan).unwrap().1);
    assert_eq!(store.usage_per_model("").unwrap()[0].3,1);
    assert_eq!(store.spent("",None).unwrap(),plan.hold_usd());
}

#[test]
fn malformed_or_tool_output_cannot_be_displayed_or_trigger_actions() {
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    let (job, _) = claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    let mut raw = response("completed");
    raw["output"][0]["type"] = json!("function_call");
    raw["id"] = json!("resp_/../../other");
    assert!(save(&store, job, &raw).is_err());
    let pending = load(&store, &doc.id()).unwrap().unwrap();
    raw["id"] = json!("resp_test");
    let stopped = save(&store, pending, &raw).unwrap();
    assert_eq!(stopped["status"], "stopped");
    assert!(stopped["text"].is_null());
    assert_eq!(stopped["charged_usd"], 0.0002);
}

#[test]
fn a_computer_transfer_excludes_provider_receipts() {
    crate::backup_file::tests::has_a_place("document_review:synthetic");
}

#[test]
fn a_different_response_model_keeps_the_hold_and_blocks_the_next_paid_review() {
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    let (job, _) = claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    let mut changed = response("completed");
    changed["model"] = json!("unlisted-snapshot");
    assert!(save(&store, job, &changed).is_err());
    let pending = load(&store, &doc.id()).unwrap().unwrap().public();
    assert_eq!(pending["status"], "unconfirmed");
    assert!(pending["charged_usd"].is_null());
    assert_eq!(store.spent("", None).unwrap(), plan.hold_usd());
    store.kv_set("spending_limits", r#"{"day":1}"#).unwrap();
    let next = Document { text: "A different report.".into(), ..doc };
    let choices = options(&store, &cfg, &next).unwrap();
    assert!(!choices.is_empty() && choices.iter().all(|choice| choice.blocked.is_some()));
    assert_eq!(store.usage_per_model("").unwrap()[0].3, 1);
}

#[test]
fn a_completed_review_with_unusable_usage_keeps_the_reservation() {
    for field in ["input_tokens", "output_tokens"] {
        let (store, cfg, doc) = setup();
        let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
        let (job, _) = claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
        let mut raw = response("completed");
        raw["usage"][field] = json!(0);
        let saved = save(&store, job, &raw).unwrap();
        assert_eq!(saved["status"], "completed");
        assert!(saved["charged_usd"].is_null());
        assert_eq!(store.spent("", None).unwrap(), plan.hold_usd());
    }
}

#[test]
fn a_saved_review_keeps_its_approved_daily_override_when_the_price_changes() {
    use crate::spend_guardrails::{self, TokenPrice};
    let (store, cfg, doc) = setup();
    spend_guardrails::save_price(&store, &cfg.llm.model, Some(TokenPrice { input: 3.0, output: 5.0 })).unwrap();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    let (job, _) = claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    save(&store, job, &response("queued")).unwrap();
    spend_guardrails::save_price(&store, &cfg.llm.model, None).unwrap();
    let pending = load(&store, &doc.id()).unwrap().unwrap();
    let settled = save(&store, pending, &response("completed")).unwrap();
    assert_eq!(settled["charged_usd"], 0.0002);
    assert_eq!(spend_guardrails::report(&store).unwrap().utc.usd, 0.004);
}

#[test]
fn a_review_that_was_turned_down_can_be_sent_again_at_no_cost() {
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    let claim = || claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    assert!(claim().1);
    receipts::withdraw(&store, &doc.id()).unwrap();
    assert!(load(&store, &doc.id()).unwrap().is_none());
    assert_eq!(store.spent("", None).unwrap(), 0.0);
    assert!(store.usage_per_model("").unwrap().is_empty());
    let (job, again) = claim();
    assert!(again);
    save(&store, job, &response("queued")).unwrap();
    assert!(receipts::withdraw(&store, &doc.id()).is_err(), "one that the provider took is not taken back");
}

#[test]
fn the_owner_can_end_an_unconfirmed_review_either_way() {
    for charged in [true, false] {
        let (store, cfg, doc) = setup();
        let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
        claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
        let later = now_ts() + paid_text::STILL_OPEN;
        assert!(receipts::discard(&store, &doc.id(), charged, now_ts()).is_err(), "it may still be on its way");
        assert!(paid_text::unconfirmed(&store, later).unwrap().is_empty(), "the review itself is where it is ended");
        receipts::discard(&store, &doc.id(), charged, later).unwrap();
        assert!(load(&store, &doc.id()).unwrap().is_none());
        assert_eq!(store.spent("", None).unwrap(), if charged { plan.hold_usd() } else { 0.0 });
        assert!(paid_text::unconfirmed(&store, later).unwrap().is_empty());
        assert!(claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap().1);
    }
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    let (job, _) = claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    save(&store, job, &response("queued")).unwrap();
    let later = now_ts() + paid_text::STILL_OPEN;
    assert!(receipts::discard(&store, &doc.id(), false, later).is_err(), "the provider still works on it and will charge");
    receipts::discard(&store, &doc.id(), true, later).unwrap();
    assert_eq!(store.spent("", None).unwrap(), plan.hold_usd());
    let (store, cfg, doc) = setup();
    let plan = &options(&store, &cfg, &doc).unwrap()[0].quote;
    let (job, _) = claim(&store, &cfg, "fixture", &doc, Window::Standard, plan).unwrap();
    save(&store, job, &response("completed")).unwrap();
    assert!(receipts::discard(&store, &doc.id(), false, now_ts() + paid_text::STILL_OPEN).is_err(), "an answer stays");
}

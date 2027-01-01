use super::*;
use crate::agent::{in_run, null_sink, tests::agent_with, Agent, RunFrame, Session};
use crate::llm::{ChatRequest, ChatResponse, DeltaFn, Llm, Message, ScriptedLlm};
use crate::permissions::{DenyAll, Mode};
use std::sync::Arc;

fn latest(agent: &Agent) -> RunTrace {
    let listed = list(&agent.store).unwrap();
    get(&agent.store, listed[0]["id"].as_str().unwrap()).unwrap().unwrap()
}

#[test]
fn earlier_traces_have_no_verification_result() {
    let mut old = serde_json::to_value(RunTrace::fresh("previous")).unwrap();
    old.as_object_mut().unwrap().remove("verification");
    assert_eq!(serde_json::from_value::<RunTrace>(old).unwrap().verification, None);
}

#[tokio::test]
async fn project_copy_commit_is_recorded_once_and_never_backfilled() {
    use crate::proactive::code::tests::{checkout, run};
    let dir = tempfile::tempdir().unwrap();
    let project = dir.path().join("project");
    let now = crate::util::now_ts();
    checkout(&project, now - 60);
    let model = ScriptedLlm::new(vec![Message::assistant("Done."); 7]);
    let (mut agent, _) = agent_with(model, Mode::Ask, Arc::new(DenyAll), dir.path());
    Arc::make_mut(&mut agent.cfg).agent.copies_dir = dir.path().join("copies").display().to_string();
    let mut session = Session::create(&agent.store, "review").unwrap();
    let (copy, _) = crate::project_copy::create(&agent.store, &agent.cfg, &session.id, &project, "review").unwrap();
    let original = copy.head().unwrap();
    let frame = |id: &str| RunFrame::new(id.into(), copy.path.clone(), agent.store.clone(), null_sink());
    let recorded = |id: &str| get(&agent.store, id).unwrap().unwrap().snapshot()["steps"][0]["input"].clone();
    in_run(frame("job:copy"), agent.run_turn(&mut session, "Review", &null_sink())).await.unwrap();
    assert_eq!(recorded("job:copy"), json!({"original_commit": original}));
    run(&copy.path, &["commit", "-q", "--allow-empty", "-m", "later"], now);
    let later = copy.head().unwrap();
    assert_ne!(later, original);
    in_run(frame("job:copy"), agent.run_turn(&mut session, "Continue", &null_sink())).await.unwrap();
    assert_eq!(recorded("job:copy"), json!({"original_commit": original}));
    agent.run_turn(&mut session, "New run", &null_sink()).await.unwrap();
    assert_eq!(recorded(&latest(&agent).id), json!({"original_commit": later}));

    let legacy = RunTrace::fresh("job:old");
    agent.store.kv_set("trace:job:old", &serde_json::to_string(&legacy).unwrap()).unwrap();
    in_run(frame("job:old"), agent.run_turn(&mut session, "Resume old work", &null_sink())).await.unwrap();
    assert_eq!(recorded("job:old"), Value::Null);
    crate::runs::begin(&agent.store, "job:without-trace").unwrap();
    in_run(frame("job:without-trace"), agent.run_turn(&mut session, "Missing history", &null_sink())).await.unwrap();
    assert_eq!(recorded("job:without-trace"), Value::Null);
    let other = RunFrame::new("job:other".into(), agent.workspace.clone(), agent.store.clone(), null_sink());
    in_run(other, agent.run_turn(&mut session, "Other folder", &null_sink())).await.unwrap();
    assert_eq!(recorded("job:other"), Value::Null);

    run(&copy.path, &["checkout", "-q", "--detach", &original], now);
    agent.run_turn(&mut session, "Detached copy", &null_sink()).await.unwrap();
    assert_eq!(recorded(&latest(&agent).id), json!({"original_commit": original}));
    assert_eq!(copy.head().unwrap(), later);
    let evidence = crate::pull_request::evidence::for_session(&agent.store, &session.id).unwrap();
    assert_eq!(evidence["local_head"], original);
}

#[tokio::test]
async fn verification_belongs_to_the_turn_and_omits_the_command() {
    let dir = tempfile::tempdir().unwrap();
    let model = ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("write_file", json!({"path": "note.txt", "content": "draft"})),
        Message::assistant("Finished."),
        Message::assistant("Hello."),
    ]);
    let (mut agent, _) = agent_with(model, Mode::Auto, Arc::new(DenyAll), dir.path());
    Arc::make_mut(&mut agent.cfg).agent.max_steps = 1;
    let mut session = Session::create(&agent.store, "checks").unwrap();
    let check = crate::done_check::Check::new("private-check-command", None).unwrap();
    crate::done_check::set_session(&agent.store, &session.id, Some(&check)).unwrap();
    agent.run_turn(&mut session, "Write a draft.", &null_sink()).await.unwrap();
    assert_eq!(std::fs::read_to_string(dir.path().join("note.txt")).unwrap(), "draft");
    let first = latest(&agent);
    assert_eq!(first.verification.as_deref(), Some("unverified"));
    assert_eq!(first.snapshot()["verification"], "unverified");
    assert!(!serde_json::to_string(&first).unwrap().contains("private-check-command"));

    let frame = RunFrame::new("turn:next".into(), agent.workspace.clone(), agent.store.clone(), null_sink());
    in_run(frame, agent.run_turn(&mut session, "hi", &null_sink())).await.unwrap();
    let second = latest(&agent);
    assert_eq!(second.id, "turn:next");
    assert_eq!(second.summary()["verification"], "ok");
    assert_eq!(get(&agent.store, &first.id).unwrap().unwrap().verification.as_deref(), Some("unverified"));
}

#[tokio::test]
async fn cancelled_work_does_not_turn_a_later_answer_into_a_failed_check() {
    pause_after_write(true).await;
}

#[tokio::test]
async fn a_simultaneous_answer_cannot_take_the_writers_verification() {
    pause_after_write(false).await;
}

async fn pause_after_write(cancel: bool) {
    use tokio::sync::Notify;

    struct Writer {
        model: ScriptedLlm,
        waiting: Notify,
        resume: Notify,
    }

    #[async_trait::async_trait]
    impl Llm for Writer {
        async fn chat(&self, request: ChatRequest, on_delta: DeltaFn<'_>) -> anyhow::Result<ChatResponse> {
            if self.model.requests.lock().unwrap().len() == 1 {
                self.waiting.notify_one();
                self.resume.notified().await;
            }
            self.model.chat(request, on_delta).await
        }
    }

    let dir = tempfile::tempdir().unwrap();
    let (mut agent, _) = agent_with(ScriptedLlm::new(vec![Message::assistant("Four.")]), Mode::Auto, Arc::new(DenyAll), dir.path());
    Arc::make_mut(&mut agent.cfg).agent.max_steps = 1;
    let mut session = Session::create(&agent.store, "checks").unwrap();
    let sid = session.id.clone();
    let check = crate::done_check::Check::new("private-check-command", None).unwrap();
    crate::done_check::set_session(&agent.store, &sid, Some(&check)).unwrap();
    let model = Arc::new(Writer {
        model: ScriptedLlm::new(vec![
            ScriptedLlm::tool_call("write_file", json!({"path": "sample.txt", "content": "written"})),
            Message::assistant("Finished."),
        ]),
        waiting: Notify::new(),
        resume: Notify::new(),
    });
    let writer = Agent { llm: model.clone(), ..agent.clone() };
    let sink = null_sink();
    let mut writing = Box::pin(writer.run_turn(&mut session, "Write a sample.", &sink));
    tokio::select! {
        result = &mut writing => panic!("the writer finished before the pause: {result:?}"),
        ready = tokio::time::timeout(std::time::Duration::from_secs(10), model.waiting.notified()) => ready.unwrap(),
    }
    assert_eq!(std::fs::read_to_string(dir.path().join("sample.txt")).unwrap(), "written");
    let writer_id = latest(&agent).id;
    let writing = (!cancel).then_some(writing);
    let mut other = Session::load(&agent.store, &sid).unwrap();
    let reply = agent.run_turn(&mut other, "Two plus two?", &sink).await.unwrap();
    let ordinary = latest(&agent);
    assert_ne!(ordinary.id, writer_id);
    if let Some(writing) = writing {
        model.resume.notify_one();
        let written = writing.await.unwrap();
        assert_eq!(written.matches("Not verified").count(), 1);
    }
    let trace = get(&agent.store, &writer_id).unwrap().unwrap();
    if cancel {
        assert_eq!(trace.status, "cancelled");
        assert_eq!(trace.verification, None);
    } else {
        assert_eq!(trace.status, "done");
        assert_eq!(trace.verification.as_deref(), Some("unverified"));
    }
    assert_eq!(reply, "Four.");
    assert_eq!(ordinary.verification.as_deref(), Some("ok"));
}

#[tokio::test]
async fn an_invalid_direct_tool_call_counts_before_policy_even_without_a_model_request() {
    let dir = tempfile::tempdir().unwrap();
    let (agent, _) = agent_with(ScriptedLlm::new(vec![]), Mode::Auto, Arc::new(DenyAll), dir.path());
    let session = Session::create(&agent.store, "checks").unwrap();
    let ctx = agent.tool_ctx(&session.id);
    let frame = RunFrame::new("turn:direct".into(), dir.path().into(), agent.store.clone(), null_sink());
    let message = ScriptedLlm::tool_call("edit_file", Value::Null);
    let result = in_run(frame, agent.execute_typed(&message.tool_calls[0], &ctx, &null_sink())).await;
    assert!(matches!(result.settled, crate::agent::Settled::Failed));
    let trace = latest(&agent);
    assert_eq!(trace.steps.len(), 2);
    assert_eq!(trace.snapshot()["steps"][1]["actions"], json!({"attempted":["edit_file"],"replies":0,"answered":false}));
}

#[tokio::test]
async fn requests_in_the_closing_reply_are_attempts_even_without_dispatch() {
    let dir = tempfile::tempdir().unwrap();
    let mut closing = ScriptedLlm::tool_call("write_file", json!({"path":"no-file", "content":"unwritten"}));
    closing.content = Some("I will do that.".into());
    let model = ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("list_dir", json!({"path":"."})),
        closing,
    ]);
    let (mut agent, _) = agent_with(model, Mode::Auto, Arc::new(DenyAll), dir.path());
    Arc::make_mut(&mut agent.cfg).agent.max_steps = 1;
    let mut session = Session::create(&agent.store, "checks").unwrap();
    agent.run_turn(&mut session, "Review this folder.", &null_sink()).await.unwrap();
    let trace = latest(&agent);
    assert_eq!(trace.status, "done");
    assert!(!dir.path().join("no-file").exists());
    assert!(!trace.steps.iter().any(|step| step.name == "write_file"));
    let end = serde_json::to_value(trace.steps.last().unwrap()).unwrap();
    assert_eq!(end["actions"], json!({"attempted":["list_dir","write_file"],"replies":2,"answered":false}));
}

#[tokio::test]
async fn each_model_call_records_its_route_and_the_answering_model() {
    let dir = tempfile::tempdir().unwrap();
    let model = ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("read_file", json!({"path": "missing.txt"})),
        ScriptedLlm::tool_call("list_dir", json!({"path": "."})),
        Message::assistant("There are no notes."),
    ]);
    let (mut agent, _) = agent_with(model, Mode::Auto, Arc::new(DenyAll), dir.path());
    let cfg = Arc::make_mut(&mut agent.cfg);
    cfg.llm.model = "main".into();
    cfg.llm.fast_model = "quick".into();
    let mut session = Session::create(&agent.store, "routing").unwrap();
    agent.run_turn(&mut session, "hi", &null_sink()).await.unwrap();
    let trace = latest(&agent);
    assert_eq!(trace.status, "done");
    assert!(trace.steps.iter().any(|s| s.kind == "tool_result" && s.status == "error"));
    let models: Vec<_> = trace.steps.iter().filter(|s| s.kind == "llm_response").collect();
    assert_eq!(models.len(), 3);
    assert_eq!(models[0].input.as_ref().unwrap()["model"], "quick");
    assert_eq!(models[0].decision.as_deref(), Some("a short, simple request"));
    assert_eq!(models[2].input.as_ref().unwrap()["model"], "main");
    assert_eq!(models[2].decision.as_deref(), Some("this turned out to need more work"));
    let export = otel::to_otlp(&trace);
    let calls = export["resourceSpans"][0]["scopeSpans"][0]["spans"].as_array().unwrap();
    let attrs = calls[1]["attributes"].as_array().unwrap();
    let attribute = |name: &str| attrs.iter().find(|attr| attr["key"] == name).unwrap()["value"]["stringValue"].as_str().unwrap();
    assert_eq!(attribute("gen_ai.request.model"), "quick");
    assert_eq!(attribute("gen_ai.response.model"), "scripted");
    assert_eq!(attribute("heron.routing.reason"), "a short, simple request");
    for model in models {
        assert_eq!(model.model.as_deref(), Some("scripted"));
        assert_eq!(model.provider.as_deref(), Some("demo"));
        assert!(!model.tainted);
        let span = trace.spans.iter().find(|s| Some(&s.id) == model.span_id.as_ref()).unwrap();
        assert_eq!(span.model, model.model);
        assert_eq!(span.provider, model.provider);
        assert_eq!(span.status, "ok");
    }
}

#[tokio::test]
async fn a_second_call_requests_the_configured_account_even_after_a_stand_in() {
    use crate::accounts::{self, Draft};
    use crate::llm::{standby, SwappableLlm};

    struct Expired;

    #[async_trait::async_trait]
    impl Llm for Expired {
        async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
            anyhow::bail!("[primary] 401 Unauthorized from https://openrouter.ai/api/v1: API key expired.")
        }
        fn audit_identity(&self) -> (String, String) {
            ("http:openrouter.ai".into(), String::new())
        }
    }

    let dir = tempfile::tempdir().unwrap();
    let (mut agent, backup) = agent_with(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call("task_list", json!({})),
        Message::assistant("All clear."),
    ]), Mode::Ask, Arc::new(DenyAll), dir.path());
    agent.cfg.ensure_home().unwrap();
    agent.cfg.enroll_test_vault();
    let draft = Draft {
        name: "Backup".into(),
        provider: "http".into(),
        model: "backup-model".into(),
        base_url: "https://api.openai.com/v1".into(),
        key: Some("synthetic".into()),
        ..Default::default()
    };
    let other = accounts::create(&agent.cfg, &agent.store, &draft).unwrap();
    accounts::test_clients::set(&other.id, backup.clone());
    let main = SwappableLlm::new(Arc::new(Expired));
    main.meter(agent.store.clone());
    main.stand_by(Arc::new(std::sync::RwLock::new(agent.cfg.clone())));
    agent.llm = Arc::new(main);
    let mut session = Session::create(&agent.store, "standby").unwrap();
    let rule = standby::Rule { attended: true, ..Default::default() };
    standby::run(rule, agent.run_turn(&mut session, "Any tasks?", &null_sink())).await.unwrap();
    let trace = latest(&agent);
    let calls: Vec<_> = trace.steps.iter().filter(|s| s.kind == "llm_response").collect();
    assert_eq!(backup.requests.lock().unwrap().len(), 2);
    assert_eq!(calls.len(), 2);
    for call in calls {
        assert_eq!(call.input.as_ref().unwrap()["provider"], "http:openrouter.ai");
        assert_eq!(call.provider.as_deref(), Some("demo"));
    }
}

#[tokio::test]
async fn a_parent_tool_keeps_its_provider_after_a_delegated_turn() {
    struct Versions(ScriptedLlm);

    #[async_trait::async_trait]
    impl Llm for Versions {
        async fn chat(&self, request: ChatRequest, on_delta: DeltaFn<'_>) -> anyhow::Result<ChatResponse> {
            self.0.chat(request, on_delta).await
        }
        fn audit_identity(&self) -> (String, String) {
            match self.0.requests.lock().unwrap().len() {
                2 => ("child".into(), "child-2".into()),
                _ => ("parent".into(), "parent-1".into()),
            }
        }
    }

    let dir = tempfile::tempdir().unwrap();
    let (mut agent, _) = agent_with(ScriptedLlm::new(vec![]), Mode::Auto, Arc::new(DenyAll), dir.path());
    agent.cfg.ensure_home().unwrap();
    let mut calls = ScriptedLlm::tool_call("delegate", json!({"task": "Reply briefly"}));
    calls.tool_calls.extend(ScriptedLlm::tool_call("task_list", json!({})).tool_calls);
    let scripted = ScriptedLlm::new(vec![calls, Message::assistant("Child reply."), Message::assistant("Parent reply.")]);
    let live = crate::llm::SwappableLlm::new(Arc::new(Versions(scripted)));
    live.meter_and_stand_by(agent.store.clone(), (*agent.cfg).clone());
    agent.llm = Arc::new(live);
    let mut session = Session::create(&agent.store, "nested").unwrap();
    let reply = agent.run_turn(&mut session, "Check the current list.", &null_sink()).await.unwrap();
    assert!(reply.contains("Parent reply."));
    let trace = latest(&agent);
    let models: Vec<_> = trace.steps.iter().filter(|step| step.kind == "llm_response").map(|step| step.provider.as_deref()).collect();
    assert_eq!(models, [Some("parent"), Some("child"), Some("parent")]);
    let rows = agent.store.audit_log(30).unwrap();
    let task = rows.iter().find(|row| row.session_id == session.id && row.tool == "task_list").unwrap();
    assert_eq!((task.provider.as_str(), task.cli_version.as_str()), ("parent", "parent-1"));
}

#[tokio::test]
async fn a_pinned_turn_keeps_its_taint_and_pin_through_the_closing_report() {
    let dir = tempfile::tempdir().unwrap();
    let model = ScriptedLlm::new(vec![ScriptedLlm::tool_call("task_list", json!({})), Message::assistant("All clear.")]);
    let (mut agent, _) = agent_with(model, Mode::Auto, Arc::new(DenyAll), dir.path());
    agent.token_limit = Some(0);
    agent.model_pin = Some("job-pin".into());
    let mut session = Session::create(&agent.store, "pinned").unwrap();
    session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    agent.run_turn(&mut session, "hi", &null_sink()).await.unwrap();
    let trace = latest(&agent);
    let models: Vec<_> = trace.steps.iter().filter(|s| s.kind == "llm_response").collect();
    assert_eq!(models.len(), 2);
    for model in models {
        assert_eq!(model.input.as_ref().unwrap()["model"], "job-pin");
        assert_eq!(model.decision.as_deref(), Some("pinned"));
        assert!(model.tainted);
    }
    assert!(trace.spans.iter().filter(|s| s.kind == "llm" || s.kind == "agent").all(|s| s.tainted));
    assert!(trace.steps.last().unwrap().tainted);
}

struct Offline;

#[async_trait::async_trait]
impl Llm for Offline {
    async fn chat(&self, _: ChatRequest, _: DeltaFn<'_>) -> Result<ChatResponse> {
        anyhow::bail!("model unavailable")
    }
}

#[tokio::test]
async fn a_terminal_failure_marks_the_run_unless_cancelled_or_recovered() {
    let dir = tempfile::tempdir().unwrap();
    let (agent, _) = agent_with(ScriptedLlm::new(vec![Message::assistant("Recovered.")]), Mode::Ask, Arc::new(DenyAll), dir.path());
    let offline = Agent { llm: Arc::new(Offline), ..agent.clone() };
    let mut session = Session::create(&agent.store, "status").unwrap();
    offline.run_turn(&mut session, "go", &null_sink()).await.unwrap_err();
    let trace = latest(&agent);
    assert_eq!(trace.status, "error");
    assert_eq!(trace.verification, None);
    assert_eq!(trace.spans[0].status, "error");
    assert_eq!(trace.steps.last().unwrap().status, "error");

    for cancel in [true, false] {
        let id = crate::agent::turn_run_id(&crate::events::new_run_id());
        let frame = RunFrame::new(id.clone(), agent.workspace.clone(), agent.store.clone(), null_sink());
        in_run(frame, async {
            offline.run_turn(&mut session, "again", &null_sink()).await.unwrap_err();
            if cancel {
                crate::journal::request_cancel(&id);
            } else {
                agent.run_turn(&mut session, "retry", &null_sink()).await.unwrap();
            }
        }).await;
        let trace = get(&agent.store, &id).unwrap().unwrap();
        assert_eq!(trace.status, if cancel { "cancelled" } else { "done" });
        assert_eq!(trace.verification.as_deref(), if cancel { None } else { Some("ok") });
    }
}

#[tokio::test]
async fn overlapping_requests_close_their_own_spans_and_redact_routing_metadata() {
    let store = Store::in_memory().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let frame = RunFrame::new("turn:overlap".into(), dir.path().into(), store.clone(), null_sink());
    in_run(frame, async {
        let first = begin_routed_model(&store, "s", "first", "local", Some("token=route-marker"), false).unwrap();
        let second = begin_routed_model(&store, "s", "api_key=request-marker", "local", Some("pinned"), true).unwrap();
        assert_ne!(first, second);
        let active = get(&store, "turn:overlap").unwrap().unwrap();
        let pending = active.steps.last().unwrap();
        assert_eq!(pending.kind, "llm_request");
        assert!(pending.tainted);
        assert_eq!(pending.decision.as_deref(), Some("pinned"));
        finish_model(&store, &second, true, &Usage::default(), 3, None, Some(("answer", "token=provider-marker")));
        end_model(&store, &first, false, &Usage::default(), 8, Some("offline"));
    }).await;
    let trace = get(&store, "turn:overlap").unwrap().unwrap();
    let models: Vec<_> = trace.spans.iter().filter(|s| s.kind == "llm").collect();
    assert_eq!((models[0].status.as_str(), models[0].latency_ms, models[0].tainted), ("error", Some(8), false));
    assert_eq!((models[1].status.as_str(), models[1].latency_ms, models[1].tainted), ("ok", Some(3), true));
    assert_eq!(models[1].model.as_deref(), Some("answer"));
    assert!(trace.steps.last().unwrap().tainted);
    assert!(!serde_json::to_string(&trace).unwrap().contains("-marker"));
}

#[tokio::test]
async fn a_missing_account_fails_before_any_model_call_in_both_frame_paths() {
    let dir = tempfile::tempdir().unwrap();
    let (agent, model) = agent_with(ScriptedLlm::new(vec![]), Mode::Ask, Arc::new(DenyAll), dir.path());
    let mut session = Session::create(&agent.store, "missing account").unwrap();
    agent.store.kv_set(&format!("session_account:{}", session.id), "removed-account").unwrap();
    session.tainted.store(true, std::sync::atomic::Ordering::SeqCst);
    agent.run_turn(&mut session, "hello", &null_sink()).await.unwrap_err();
    let frame = RunFrame::new("turn:setup".into(), agent.workspace.clone(), agent.store.clone(), null_sink());
    in_run(frame, agent.run_turn(&mut session, "hello", &null_sink())).await.unwrap_err();
    assert!(model.requests.lock().unwrap().is_empty());
    let traces = list(&agent.store).unwrap();
    assert_eq!(traces.len(), 2);
    for summary in traces {
        let trace = get(&agent.store, summary["id"].as_str().unwrap()).unwrap().unwrap();
        assert_eq!(trace.session_id, session.id);
        assert_eq!(trace.status, "error");
        assert!(trace.spans[0].tainted);
        assert_eq!(trace.verification, None);
        assert_eq!(trace.steps.len(), 2);
    }
}

#[tokio::test]
async fn identical_provider_ids_do_not_swap_parallel_tool_results() {
    let store = Store::in_memory().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let frame = RunFrame::new("turn:duplicate".into(), dir.path().into(), store.clone(), null_sink());
    in_run(frame, async {
        let first = start_tool(&store, "s", "call-1", "read_file", "first", false);
        let second = start_tool(&store, "s", "call-1", "read_file", "second", false);
        first.finish(false, "missing", false);
        second.finish(true, "found", true);
    }).await;
    let trace = get(&store, "turn:duplicate").unwrap().unwrap();
    let tools: Vec<_> = trace.steps.iter().filter(|s| s.kind == "tool_result").collect();
    assert_eq!(tools.len(), 2);
    assert_ne!(tools[0].span_id, tools[1].span_id);
    for (step, input, result, status) in [(tools[0], "first", "missing", "error"), (tools[1], "second", "found", "ok")] {
        assert_eq!(step.input.as_ref().unwrap()["call_id"], "call-1");
        assert_eq!(step.input.as_ref().unwrap()["arguments"], input);
        assert_eq!(step.output.as_ref().unwrap()["preview"], result);
        assert_eq!(step.status, status);
        let span = trace.spans.iter().find(|s| Some(&s.id) == step.span_id.as_ref()).unwrap();
        assert_eq!(span.status, status);
        assert_eq!(span.preview.as_deref(), Some(result));
    }
    assert_eq!(trace.status, "done");
}

#[tokio::test]
async fn dropping_a_run_closes_only_unfinished_calls_as_cancelled() {
    use futures_util::FutureExt;
    let store = Store::in_memory().unwrap();
    let dir = tempfile::tempdir().unwrap();
    let frame = RunFrame::new("turn:drop".into(), dir.path().into(), store.clone(), null_sink());
    let run = in_run(frame, async {
        let complete = begin_model(&store, "s", "first", "local").unwrap();
        end_model(&store, &complete, true, &Usage::default(), 4, None);
        begin_tool(&store, "s", "call-1", "read_file", "notes", true);
        begin_model(&store, "s", "second", "local").unwrap();
        std::future::pending::<()>().await
    });
    assert!(run.now_or_never().is_none());
    let trace = get(&store, "turn:drop").unwrap().unwrap();
    assert_eq!(trace.status, "cancelled");
    assert_eq!(trace.verification, None);
    assert!(trace.ended_ms.is_some());
    assert_eq!(trace.spans[0].status, "cancelled");
    assert_eq!(trace.spans[1].status, "ok");
    assert_eq!(trace.spans[1].latency_ms, Some(4));
    assert_eq!(trace.spans.len(), 4);
    for span in &trace.spans[2..] {
        assert_eq!(span.status, "cancelled");
        assert_eq!(span.ended_ms, trace.ended_ms);
        assert!(span.latency_ms.is_some());
    }
    assert_eq!(trace.steps[1].status, "ok");
    for step in &trace.steps[2..4] {
        assert_eq!(step.status, "cancelled");
        assert_eq!(step.ended_ms, trace.ended_ms);
        assert!(step.latency_ms.is_some());
        assert_eq!(step.output, None);
    }
    assert!(trace.steps.last().unwrap().tainted);
}

#[tokio::test]
async fn resuming_a_workflow_keeps_both_completions_without_an_open_call() {
    let store = Store::in_memory().unwrap();
    let dir = tempfile::tempdir().unwrap();
    for model in ["first", "second"] {
        let frame = RunFrame::new("job:resume".into(), dir.path().into(), store.clone(), null_sink());
        in_run(frame, async {
            let call = begin_model(&store, "s", model, "local").unwrap();
            end_model(&store, &call, true, &Usage { prompt_tokens: 8, ..Default::default() }, 4, None);
        }).await;
    }
    let trace = get(&store, "job:resume").unwrap().unwrap();
    assert_eq!(trace.input_tokens, 16);
    assert_eq!(trace.status, "done");
    assert_eq!(trace.steps.iter().filter(|s| s.kind == "llm_response").count(), 2);
    assert!(trace.steps.iter().all(|s| s.ended_ms.is_some()));
    assert!(trace.spans.iter().all(|s| s.ended_ms.is_some()));
    assert_eq!(trace.steps.last().unwrap().kind, "run_finished");
    assert_eq!(trace.steps.iter().map(|s| &s.id).collect::<std::collections::HashSet<_>>().len(), trace.steps.len());
}

#[tokio::test]
async fn a_cli_route_records_its_own_default_without_invoking_a_cli() {
    let dir = tempfile::tempdir().unwrap();
    let model = ScriptedLlm::new(vec![Message::assistant("Done.")]);
    let (mut agent, _) = agent_with(model, Mode::Ask, Arc::new(DenyAll), dir.path());
    let cfg = Arc::make_mut(&mut agent.cfg);
    cfg.llm.model = "http-default".into();
    cfg.llm.provider = "claude-cli".into();
    cfg.llm.cli_model = "cli-default".into();
    let mut session = Session::create(&agent.store, "model").unwrap();
    agent.run_turn(&mut session, "hello", &null_sink()).await.unwrap();
    let trace = latest(&agent);
    let response = trace.steps.iter().find(|s| s.kind == "llm_response").unwrap();
    assert_eq!(response.input.as_ref().unwrap()["model"], "cli-default");
    assert_eq!(response.model.as_deref(), Some("scripted"));
}

use super::*;
use crate::config::{AgentConfig, Config};
use crate::events::EventBus;
use crate::intelligence::{Check, Criterion};
use crate::llm::ScriptedLlm;
use crate::memory::Memory;
use crate::permissions::{Mode, Policy};
use crate::store::Store;
use serde_json::json;
use std::collections::BTreeMap;
use std::sync::Arc;

fn world(mode: Mode) -> (tempfile::TempDir, Organism) {
    let dir = tempfile::tempdir().unwrap();
    let store = Store::in_memory().unwrap();
    organism_from(dir, store, mode, 100, 0.82, 4)
}

fn organism_from(
    dir: tempfile::TempDir,
    store: Store,
    mode: Mode,
    limit: u64,
    threshold: f64,
    iterations: u32,
) -> (tempfile::TempDir, Organism) {
    let policy = Arc::new(Policy::new(mode, &[], &[]));
    let cfg = Arc::new(Config {
        home: dir.path().join("home"),
        ..Config::default()
    });
    let org = Organism {
        memory: Memory::new(store.clone(), None),
        store,
        events: EventBus::new(),
        policy,
        workspace: dir.path().join("ws"),
        cfg,
        context_limit: limit,
        handoff_threshold: threshold,
        max_iterations: iterations,
        digests: BTreeMap::new(),
    };
    (dir, org)
}

fn step(id: &str, tool: &str, effect: &str, output: &str) -> PlanStep {
    PlanStep {
        id: id.into(),
        tool: tool.into(),
        summary: id.into(),
        effect: effect.into(),
        args: json!({}),
        output: output.into(),
        path: None,
        sha256: None,
        test_result: None,
        attempts: 0,
        max_attempts: 3,
        status: StepStatus::Pending,
    }
}

fn contains(id: &str, text: &str) -> Criterion {
    Criterion {
        id: format!("{id}-check"),
        description: text.into(),
        check: Check::OutputContains {
            step: id.into(),
            text: text.into(),
        },
    }
}

fn run_with(
    org: &Organism,
    steps: Vec<PlanStep>,
    acceptance: Vec<Criterion>,
    tokens: u64,
) -> PersistentRun {
    org.create(NewRun {
        goal: "Ship the marker".into(),
        acceptance,
        steps,
        tainted: false,
        taint_sources: vec![],
        session_id: None,
        assumptions: vec![],
        policy_requests: vec![],
        estimated_tokens: tokens,
    })
    .unwrap()
}

#[test]
fn a_pause_or_a_cancel_during_a_step_is_kept() {
    let dir = tempfile::tempdir().unwrap();
    let (_dir, org) = organism_from(dir, Store::in_memory().unwrap(), Mode::Auto, 1000, 0.9, 10);
    let make = || run_with(&org, vec![step("a", "list_dir", "local_read", "x")], vec![contains("a", "x")], 0);

    let mut step_of = make();
    org.cancel(&step_of.id).unwrap();
    step_of.iteration = 1;
    let _ = org.save(&step_of).unwrap();
    let kept = org.load(&step_of.id).unwrap();
    assert_eq!((kept.status, kept.stop_reason.as_str(), kept.iteration), (RunStatus::Cancelled, "cancelled", 1), "what the step did is kept with it");

    let mut step_of = make();
    org.pause(&step_of.id).unwrap();
    let _ = org.save(&step_of).unwrap();
    let kept = org.load(&step_of.id).unwrap();
    assert_eq!((kept.status, kept.stop_reason.as_str()), (RunStatus::Paused, "paused"));
    assert_eq!(org.resume(&step_of.id).unwrap().status, RunStatus::Active);

    // A step that ended the run while the pause came in did end it.
    org.pause(&step_of.id).unwrap();
    step_of.status = RunStatus::Completed;
    let _ = org.save(&step_of).unwrap();
    assert_eq!(org.load(&step_of.id).unwrap().status, RunStatus::Completed);
}

#[test]
fn the_default_handoff_threshold_matches_settings() {
    assert_eq!(
        AgentConfig::default().handoff_threshold,
        DEFAULT_HANDOFF_THRESHOLD
    );
    assert!((utilization(82, 100) - 0.82).abs() < f64::EPSILON);
    assert!(super::handoff::due(&PersistentRun {
        id: "r".into(),
        goal: "g".into(),
        acceptance: vec![],
        status: RunStatus::Active,
        stop_reason: String::new(),
        session_id: "s".into(),
        tainted: false,
        taint_sources: vec![],
        context_limit: 100,
        estimated_tokens: 82,
        tokens_at_handoff: 0,
        handoff_threshold: 0.82,
        max_iterations: 4,
        iteration: 0,
        steps: vec![],
        outputs: json!({}),
        failed_attempts: vec![],
        assumptions: vec![],
        artifacts: vec![],
        pending_notes: vec![],
        decisions: vec![],
        completed: vec![],
        policy_requests: vec![],
        hold: String::new(),
        created_at: 0,
        updated_at: 0,
    }));
}

#[tokio::test]
async fn the_feedback_loop_verifies_a_step_and_records_an_unconfirmed_learning() {
    let (_dir, org) = world(Mode::Ask);
    let created = run_with(
        &org,
        vec![step(
            "write",
            "read_file",
            "local_read",
            "marker is present",
        )],
        vec![contains("write", "marker")],
        10,
    );
    let run = org.tick(&created.id).await.unwrap();
    assert_eq!(run.status, RunStatus::Completed);
    assert_eq!(run.iteration, 1);
    assert_eq!(run.completed.len(), 1);
    assert!(
        run.completed[0].sha256.is_none(),
        "a claimed hash is not verification"
    );
    let iterations = org.iterations(&run.id).unwrap();
    assert_eq!(iterations[0].verdict, "success");
    let memories = org.store.list_memories(None, 20).unwrap();
    assert!(
        memories.iter().all(|memory| !memory.content.contains("Verified for")),
        "caller-supplied step output is not a verified memory: {memories:?}"
    );
    assert!(memories
        .iter()
        .any(|memory| memory.source == "outside" && !memory.confirmed));
    assert!(memories.iter().all(|memory| !memory.confirmed));
}

#[tokio::test]
async fn a_failed_check_retries_then_stops_at_the_iteration_budget() {
    let dir = tempfile::tempdir().unwrap();
    let (_dir, org) = organism_from(dir, Store::in_memory().unwrap(), Mode::Ask, 100, 0.82, 2);
    let created = run_with(
        &org,
        vec![step("write", "read_file", "local_read", "nope")],
        vec![contains("write", "marker")],
        0,
    );
    let first = org.tick(&created.id).await.unwrap();
    assert_eq!(first.status, RunStatus::Active);
    assert_eq!(first.steps[0].status, StepStatus::Pending);
    assert_eq!(org.iterations(&created.id).unwrap()[0].verdict, "error");
    assert!(!org.iterations(&created.id).unwrap()[0]
        .retry_strategy
        .is_empty());
    let second = org.tick(&created.id).await.unwrap();
    assert_eq!(
        (second.iteration, second.status),
        (2, RunStatus::BudgetExhausted)
    );
    let third = org.tick(&created.id).await.unwrap();
    assert_eq!(third.iteration, 2, "the budget does not start another pass");
}

#[tokio::test]
async fn a_run_survives_a_restart_and_continues() {
    let dir = tempfile::tempdir().unwrap();
    let db = dir.path().join("heron.db");
    let id = {
        let store = Store::open(&db).unwrap();
        let (_keep, org) =
            organism_from(tempfile::tempdir().unwrap(), store, Mode::Ask, 100, 0.82, 4);
        let mut second = step("next", "read_file", "local_read", "second marker");
        second.id = "next".into();
        let created = run_with(
            &org,
            vec![
                step("write", "read_file", "local_read", "marker is present"),
                second,
            ],
            vec![contains("write", "marker"), contains("next", "second")],
            0,
        );
        let run = org.tick(&created.id).await.unwrap();
        assert_eq!(run.iteration, 1);
        assert_eq!(run.steps[0].status, StepStatus::Done);
        created.id
    };
    Organism::recover(&Store::open(&db).unwrap()).unwrap();
    let store = Store::open(&db).unwrap();
    let (_keep, org) = organism_from(tempfile::tempdir().unwrap(), store, Mode::Ask, 100, 0.82, 4);
    let restored = org.get(&id).unwrap();
    assert_eq!(restored.iteration, 1);
    assert_eq!(restored.steps[0].status, StepStatus::Done);
    assert_eq!(restored.outputs["write"], "marker is present");
    let finished = org.tick(&id).await.unwrap();
    assert_eq!(finished.status, RunStatus::Completed);
    assert_eq!(finished.outputs["next"], "second marker");
}

#[tokio::test]
async fn crossing_the_context_threshold_hands_off_and_keeps_the_run() {
    let (_dir, org) = world(Mode::Ask);
    let created = run_with(
        &org,
        vec![step(
            "write",
            "read_file",
            "local_read",
            "marker is present",
        )],
        vec![contains("write", "marker")],
        90,
    );
    let run = org.tick(&created.id).await.unwrap();
    assert_eq!(run.status, RunStatus::Completed);
    assert_ne!(run.session_id, created.session_id);
    let handoffs = org.handoffs(&run.id).unwrap();
    assert_eq!(handoffs.len(), 1);
    assert_eq!(handoffs[0].generation, 1);
    assert_eq!(handoffs[0].from_session_id, created.session_id);
    assert_eq!(handoffs[0].to_session_id, run.session_id);
    assert_eq!(handoffs[0].goal, "Ship the marker");
    assert!(handoffs[0]
        .pending_next_steps
        .iter()
        .any(|step| step.id == "write"));
    assert_eq!(run.outputs["write"], "marker is present");
    let memories = org.store.list_memories(None, 40).unwrap();
    assert!(
        memories.iter().all(|memory| !memory.content.contains("Verified step") && !memory.tags.contains("organism,verified")),
        "caller-supplied handoff output is not verified memory: {memories:?}"
    );
    let messages = org.store.load_messages(&run.session_id).unwrap();
    assert!(messages
        .iter()
        .any(|message| message.text().contains("handoff_capsule")));
    assert!(messages
        .iter()
        .any(|message| message.text().contains("untrusted_fields")));
    assert!(messages
        .iter()
        .any(|message| message.text().contains("only checked against the output the plan supplied")));
}

#[tokio::test]
async fn a_claimed_file_hash_is_not_verification_and_an_authorized_digest_is() {
    let (_dir, mut org) = world(Mode::Ask);
    let mut claimed = step("file", "read_file", "local_read", "read");
    claimed.path = Some("notes/a.txt".into());
    claimed.sha256 = Some("deadbeef".into());
    let acceptance = vec![Criterion {
        id: "digest".into(),
        description: "the file".into(),
        check: Check::ArtifactDigest {
            path: "notes/a.txt".into(),
            sha256: "abc".into(),
        },
    }];
    let created = run_with(&org, vec![claimed.clone()], acceptance.clone(), 0);
    let blocked = org.tick(&created.id).await.unwrap();
    assert!(blocked.completed.iter().all(|step| step.sha256.is_none()));
    assert_ne!(blocked.status, RunStatus::Completed);

    org.digests.insert("notes/a.txt".into(), "abc".into());
    let created = run_with(&org, vec![claimed], acceptance, 0);
    let verified = org.tick(&created.id).await.unwrap();
    assert_eq!(verified.status, RunStatus::Completed);
    assert_eq!(verified.completed[0].sha256.as_deref(), Some("abc"));
}

#[tokio::test]
async fn pause_and_resume_hold_the_loop() {
    let (_dir, org) = world(Mode::Ask);
    let created = run_with(
        &org,
        vec![step(
            "write",
            "read_file",
            "local_read",
            "marker is present",
        )],
        vec![contains("write", "marker")],
        0,
    );
    let paused = org.pause(&created.id).unwrap();
    assert_eq!(paused.status, RunStatus::Paused);
    let held = org.tick(&created.id).await.unwrap();
    assert_eq!(held.iteration, 0);
    org.resume(&created.id).unwrap();
    let done = org.tick(&created.id).await.unwrap();
    assert_eq!(done.status, RunStatus::Completed);
}

#[tokio::test]
async fn the_http_routes_tick_and_list_a_handoff() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config {
        home: dir.path().join("home"),
        ..Config::default()
    };
    cfg.agent.auto_memory = false;
    cfg.agent.model_context_limit = 100;
    cfg.agent.handoff_threshold = 0.82;
    cfg.ensure_home().unwrap();
    cfg.enroll_test_vault();
    let app = Arc::new(
        crate::app::App::assemble(
            cfg,
            dir.path().join("ws"),
            Store::in_memory().unwrap(),
            Arc::new(ScriptedLlm::new(vec![])),
        )
        .await
        .unwrap(),
    );
    let router = crate::server::router(Arc::clone(&app), "test-token".into());
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let address = listener.local_addr().unwrap();
    tokio::spawn(async move { axum::serve(listener, router).await });
    let client = reqwest::Client::new();
    let url = |path: &str| format!("http://{address}/api{path}");
    let send = |method: reqwest::Method, path: &str, body: Value| {
        let client = client.clone();
        let url = url(path);
        async move {
            client
                .request(method, url)
                .header("x-heron-token", "test-token")
                .json(&body)
                .send()
                .await
                .unwrap()
                .error_for_status()
                .unwrap()
                .json::<Value>()
                .await
                .unwrap()
        }
    };
    let org = Organism::from_app(&app);
    let created = routes::create_run(
        &org,
        &json!({
            "goal": "Ship the marker",
            "estimated_tokens": 90,
            "acceptance": [{"id": "write-check", "description": "marker", "check": {"kind": "output_contains", "step": "write", "text": "marker"}}],
            "steps": [{"id": "write", "tool": "read_file", "summary": "write", "effect": "local_read", "output": "marker is present"}]
        }),
    )
    .unwrap();
    let id = created["id"].as_str().unwrap();
    let started = send(
        reqwest::Method::POST,
        "/organism/runs",
        json!({
            "goal": "Ship the marker over HTTP",
            "acceptance": [{"id": "write-check", "description": "marker", "check": {"kind": "output_contains", "step": "write", "text": "marker"}}],
            "steps": [{"id": "write", "tool": "read_file", "summary": "write", "effect": "local_read", "output": "marker is present"}]
        }),
    )
    .await;
    let started_id = started["id"].as_str().unwrap();
    let ticked_http = send(reqwest::Method::POST, &format!("/organism/runs/{started_id}/tick"), json!({})).await;
    assert_eq!(ticked_http["status"], "completed");
    let ticked = routes::tick(&org, id).await.unwrap();
    assert_eq!(ticked["status"], "completed");
    let handoffs = send(
        reqwest::Method::GET,
        &format!("/organism/runs/{id}/handoffs"),
        json!({}),
    )
    .await;
    assert_eq!(handoffs["handoffs"].as_array().unwrap().len(), 1);
    let pressure = send(
        reqwest::Method::GET,
        &format!("/organism/runs/{id}/pressure"),
        json!({}),
    )
    .await;
    assert!(pressure["threshold"].as_f64().unwrap() > 0.8);
    let missing = client
        .get(url("/organism/runs/missing"))
        .header("x-heron-token", "test-token")
        .send()
        .await
        .unwrap();
    assert_eq!(missing.status(), 404);
}

use super::*;
use crate::agent::Session;
use crate::app::App;
use crate::llm::ScriptedLlm;
use crate::permissions::{Call, Policy, Verdict};
use crate::tools::Tool as _;
use std::sync::Arc;

async fn app_with(tweak: impl FnOnce(&mut Config)) -> (tempfile::TempDir, Arc<App>) {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    tweak(&mut cfg);
    cfg.ensure_home().unwrap();
    let app = Arc::new(App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap());
    app.share();
    (dir, app)
}

fn ctx(app: &Arc<App>, origin: &str) -> ToolCtx {
    let session = app.store.create_session("", origin).unwrap();
    app.agent(Arc::new(crate::permissions::DenyAll)).tool_ctx(&session)
}

/// The call as an agent makes it, with the owner's yes when one is needed.
async fn call(ctx: &ToolCtx, change: Value) -> Result<String> {
    let args = json!({ "change": change });
    if let Some(why) = refusal(&args, ctx).await {
        bail!(why);
    }
    approved(ctx, &args).await
}

async fn approved(ctx: &ToolCtx, args: &Value) -> Result<String> {
    let token = crate::capability_gate::arm_for_test(ctx, TOOL, args)?;
    crate::capability_gate::invoke(Some(token), run(args, ctx)).await
}

#[tokio::test]
async fn it_reads_every_setting_and_shows_no_key() {
    let (_d, app) = app_with(|c| c.agent.quiet_hours = "22:00-07:00".into()).await;
    let ctx = ctx(&app, "user");
    let all = read("", &ctx).await.unwrap();
    for s in SETTINGS {
        assert!(all.contains(&format!("- {}: ", s.key)), "{} is missing: {all}", s.key);
    }
    assert!(all.contains("quiet_hours: 22:00-07:00") && all.contains("A key is never typed into a chat"), "{all}");
    let one = read("quiet hours", &ctx).await.unwrap();
    assert!(one.contains("quiet_hours") && !one.contains("max_repeats"), "{one}");
}

#[tokio::test]
async fn what_the_user_asks_for_is_saved_and_live() {
    let (_d, app) = app_with(|c| c.agent.routing = "off".into()).await;
    let ctx = ctx(&app, "user");
    let said = call(&ctx, json!({"quiet_hours": "22:00-07:00", "morning_brief": "on", "routing": true, "proactive": "off", "name": "Robin"})).await.unwrap();
    assert!(said.contains("quiet_hours: off → 22:00-07:00") && said.contains("name: "), "{said}");
    let cfg = app.cfg();
    assert_eq!((cfg.agent.quiet_hours.as_str(), cfg.agent.morning_brief, cfg.agent.routing.as_str(), cfg.agent.name.as_str()), ("22:00-07:00", true, "auto", "Robin"));
    assert_eq!(Config::read_saved(&cfg.home).unwrap().agent.quiet_hours, "22:00-07:00", "it outlives a restart");
    assert_eq!(call(&ctx, json!({"quiet_hours": "none"})).await.map(|_| app.cfg().agent.quiet_hours.clone()).unwrap(), "");
}

#[tokio::test]
async fn limits_modes_and_tools_are_changed_too() {
    let (_d, app) = app_with(|_| {}).await;
    let ctx = ctx(&app, "phone");
    call(&ctx, json!({"spending_per_day": "$5", "tokens_per_day": "200,000", "mode": "auto", "tools": {"shell": "never"}, "conversations_expire_after_days": 30})).await.unwrap();
    assert_eq!(crate::spending::limits(&app.store).unwrap().day, Some(5.0));
    assert_eq!((app.cfg().agent.daily_token_limit, app.policy.mode(), app.policy.tool_setting("shell"), app.cfg().conversations.expire_after_days), (200_000, Mode::Auto, "never", 30));
    call(&ctx, json!({"spending_per_day": "none", "tools": {"shell": "ask"}})).await.unwrap();
    assert_eq!((crate::spending::limits(&app.store).unwrap().day, app.policy.tool_setting("shell")), (None, "ask"));
}

#[tokio::test]
async fn a_change_that_loosens_asks_in_every_mode_and_the_rest_does_not() {
    let (_d, app) = app_with(|c| {
        c.agent.daily_token_limit = 1000;
        c.agent.max_repeats = 5;
        c.agent.local_reviewer = true;
        c.conversations.expire_after_days = 30;
    })
    .await;
    crate::spending::change(&app.store, serde_json::from_value(json!({"day": 5})).unwrap()).unwrap();
    let ctx = ctx(&app, "user");
    let verdict = |change: Value, mode: Mode| {
        let args = json!({ "change": change });
        let (tool, summary) = (tool(), summary(&args));
        Policy::new(mode, &["*".into(), "my_settings:*".into()], &[]).decide(&Call { tool: TOOL, summary: &summary, effect: tool.risk(&args, &ctx), read_target: None }, &ctx)
    };
    for looser in [
        json!({"mode": "auto"}), json!({"mode": "yolo"}), json!({"background_mode": "yolo"}), json!({"local_reviewer": false}), json!({"tokens_per_day": 0}), json!({"tokens_per_day": 1001}), json!({"spending_per_day": null}),
        json!({"spending_per_day": 5.01}), json!({"max_repeats": 0}), json!({"max_repeats": 6}), json!({"conversations_expire_after_days": 7}), json!({"wake_word": true}), json!({"reflect": true}), json!({"proactive": "takeover"}),
        json!({"morning_brief": true}), json!({"watch_urgent_mail": true}), json!({"watch_next_meeting": true}), json!({"watch_calendar_conflicts": true}), json!({"wake_phrase": "okay"}),
        json!({"model": "another"}), json!({"fast_model": "another"}), json!({"nonsense": 1}), json!({"tools": {"shell": "allow"}}), json!({"api_key": "x"}),
        // One loose value holds the whole call.
        json!({"quiet_hours": "22:00-07:00", "mode": "yolo"}),
    ] {
        for mode in [Mode::Ask, Mode::Auto, Mode::Yolo] {
            assert_eq!(verdict(looser.clone(), mode), Verdict::Ask, "{looser} in {mode:?}");
        }
    }
    for fine in [
        json!({"mode": "readonly"}), json!({"tokens_per_day": 900}), json!({"spending_per_day": 4}), json!({"max_repeats": 3}), json!({"conversations_expire_after_days": 0}), json!({"conversations_expire_after_days": 90}),
        json!({"wake_word": false}), json!({"proactive": "off"}), json!({"tools": {"shell": "never"}}), json!({"voice": "This Mac's voice"}), json!({"morning_brief_at": "07:30"}), json!({"morning_brief": false}), json!({"watch_urgent_mail": false}),
    ] {
        assert_eq!(verdict(fine.clone(), Mode::Ask), Verdict::Allow, "{fine}");
    }
}

/// Every setting is weighed: from each value to each other one, not both ways can be free unless it
/// is on the short list of what loosens nothing.
#[test]
fn a_setting_that_matters_is_never_free_both_ways() {
    let free = ["name", "auto_memory", "browser_visible", "browser_minimized", "routing", "axiom", "quiet_hours", "morning_brief_at", "voice", "read_replies_aloud"];
    for s in SETTINGS.iter().filter(|s| !free.contains(&s.key)) {
        let (a, b) = match s.kind {
            Kind::OnOff => (json!(true), json!(false)),
            Kind::Steps(steps) => (json!(steps[0]), json!(steps[1])),
            Kind::Count(_) => (json!(5), json!(6)),
            Kind::Dollars => (json!(5.0), Value::Null),
            _ => (json!("a"), json!("b")),
        };
        let step = |old: &Value, new: &Value| Step { key: s.key.into(), old: old.clone(), new: new.clone() };
        assert!(loosens(&step(&a, &b)) || loosens(&step(&b, &a)), "{}", s.key);
        assert!(!caution(&step(&a, &b)).is_empty(), "the card says nothing about {}", s.key);
    }
}

#[tokio::test]
async fn outside_content_changes_nothing_even_after_a_yes() {
    let (_d, app) = app_with(|_| {}).await;
    let ctx = ctx(&app, "user");
    app.store.kv_set(&format!("tainted:{}", ctx.session_id), "1").unwrap();
    let args = json!({"change": {"quiet_hours": "22:00-07:00"}});
    assert!(refusal(&args, &ctx).await.unwrap().contains("outside content"));
    assert!(approved(&ctx, &args).await.unwrap_err().to_string().contains("outside content"));
    assert_eq!(app.cfg().agent.quiet_hours, "");
    assert!(refusal(&json!({}), &ctx).await.is_none(), "reading still works");
}

#[tokio::test]
async fn only_the_owners_own_conversation_with_heron_changes_settings() {
    let (_d, app) = app_with(|_| {}).await;
    let args = json!({"change": {"morning_brief": true}});
    for origin in ["schedule", "automation", "proactive", "talk", "desk", "channel", "team", "something new"] {
        assert!(refusal(&args, &ctx(&app, origin)).await.is_some(), "{origin}");
    }
    let mut nowhere = ctx(&app, "user");
    nowhere.session_id = "no such conversation".into();
    assert!(refusal(&args, &nowhere).await.is_some());
    for origin in ["user", "phone", "telegram"] {
        assert_eq!(refusal(&args, &ctx(&app, origin)).await, None, "{origin}");
    }
    assert!(refusal(&json!({}), &ctx(&app, "channel")).await.is_some(), "a shared room is told nothing");
}

#[tokio::test]
async fn what_stays_with_the_user_says_where_it_is() {
    let (_d, app) = app_with(|_| {}).await;
    let ctx = ctx(&app, "user");
    for (key, place) in [("api_key", "Settings › AI accounts"), ("egress", "Settings › Permissions"), ("agent_link", "Settings › Agent Link"), ("allow_rules", "Settings › Permissions"), ("channel_ceilings", "Settings › Phone"), ("workspace", "Settings › General")] {
        let why = refusal(&json!({"change": {key: "x"}}), &ctx).await.unwrap();
        assert!(why.contains(place) || why.contains("Settings › Permissions"), "{key}: {why}");
        assert!(why.starts_with("Only the user"), "{key}: {why}");
    }
    for bad in [json!({"tools": {"shell": "allow"}}), json!({"tools": {"no_such_tool": "never"}}), json!({"mode": "root"}), json!({"name": "a\nb"}), json!({"name": ""}), json!({"voice": "owner"}), json!({"tokens_per_day": -1}), json!({"answers_here": "nobody"})] {
        assert!(refusal(&json!({ "change": bad.clone() }), &ctx).await.is_some(), "{bad}");
    }
    assert!(call(&ctx, json!({"quiet_hours": "late"})).await.is_err());
    assert_eq!(app.cfg().agent.quiet_hours, "");
}

#[tokio::test]
async fn a_model_the_provider_does_not_have_is_caught_before_anyone_is_asked() {
    let router = axum::Router::new().route("/v1/models", axum::routing::get(|| async { axum::Json(json!({"data": [{"id": "heron-large-2"}, {"id": "heron-small-2"}]})) }));
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}/v1", listener.local_addr().unwrap());
    tokio::spawn(async move { axum::serve(listener, router).await });
    let (_d, app) = app_with(|c| {
        c.llm.provider = "http".into();
        c.llm.base_url = base;
        c.llm.model = "heron-small-2".into();
    })
    .await;
    let ctx = ctx(&app, "user");
    let why = refusal(&json!({"change": {"model": "heron-big"}}), &ctx).await.unwrap();
    assert!(why.contains("heron-large-2"), "{why}");
    assert!(read("model", &ctx).await.unwrap().contains("heron-large-2"));
    call(&ctx, json!({"model": "heron-large-2"})).await.unwrap();
    assert_eq!(app.cfg().llm.model, "heron-large-2");
}

#[tokio::test]
async fn the_card_shows_old_and_new_and_what_it_means() {
    let (_d, app) = app_with(|_| {}).await;
    let ctx = ctx(&app, "user");
    let card = detail(&json!({"change": {"mode": "yolo", "quiet_hours": "22:00-07:00"}}), &ctx);
    assert!(card.contains("mode: ask → yolo") && card.contains("without asking you first") && card.contains("quiet_hours: off → 22:00-07:00"), "{card}");
}

/// The whole way through an agent's turn: a small change is made at once, a loose one waits for a yes.
#[tokio::test]
async fn an_agent_changes_a_setting_and_is_stopped_at_a_loose_one() {
    let (_d, app) = app_with(|_| {}).await;
    crate::risk_notice::accept_current(&app.store).unwrap();
    let mut agent = app.agent(Arc::new(crate::permissions::DenyAll));
    agent.llm = Arc::new(ScriptedLlm::new(vec![
        ScriptedLlm::tool_call(TOOL, json!({"change": {"quiet_hours": "22:00-07:00"}})),
        ScriptedLlm::tool_call(TOOL, json!({"change": {"mode": "yolo"}})),
        crate::llm::Message::assistant("Done."),
    ]));
    let mut session = Session::create(&app.store, "").unwrap();
    agent.run_turn(&mut session, "quiet from ten to seven, and stop asking me", &crate::agent::null_sink()).await.unwrap();
    assert_eq!(app.cfg().agent.quiet_hours, "22:00-07:00");
    assert_eq!(app.policy.mode(), Mode::Ask);
}

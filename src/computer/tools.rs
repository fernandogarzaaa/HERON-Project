//! The five computer tools (heron-computer-use.md §2). Registered only on macOS with
//! `[computer] enabled = true`, and refused unless the Mac app's driver is connected and this
//! turn was offered them (a chat turn from the app or the web UI; never Telegram, schedules,
//! takeovers or parked approvals).
//!
//! Every action passes `computer::screen` here before it is sent, and the app checks it again
//! against its own permit. The policy's rule 6b decides the ask, from `computer::effect`, which
//! classifies the target from the last observation.

use super::bridge::{self, Answer, ComputerBridge, ErrorCode, Observation, Wait};
use super::{Action, Permit as GatePermit, UiElement};
use crate::permissions::Effect;
use crate::tools::{opt_i64, opt_str, FnTool, ToolCtx};
use anyhow::{anyhow, Result};
use serde_json::{json, Value};
use std::sync::Arc;

pub const UNAVAILABLE: &str = "Computer use isn't available in this conversation.";

fn schema(props: Value, required: &[&str]) -> Value {
    json!({"type": "object", "properties": props, "required": required})
}

fn safe(_: &Value, _: &ToolCtx) -> Effect {
    Effect::LocalRead
}

/// The bridge and this turn's run id, or the refusal.
fn offered(ctx: &ToolCtx) -> Result<(Arc<ComputerBridge>, String)> {
    let bridge = bridge::for_home(&ctx.cfg.home).ok_or_else(|| anyhow!(UNAVAILABLE))?;
    let run = bridge.offered(&ctx.session_id).ok_or_else(|| anyhow!(UNAVAILABLE))?;
    Ok((bridge, run))
}

fn refused(code: ErrorCode) -> anyhow::Error {
    anyhow!(code.sentence())
}

/// The core's action, for the gate and the effect.
pub fn parse_action(args: &Value) -> Option<Action> {
    let element = opt_i64(args, "element").unwrap_or(-1);
    let text = opt_str(args, "text").unwrap_or("").to_string();
    Some(match opt_str(args, "action")? {
        "click" => Action::Click { element },
        "right_click" => Action::RightClick { element },
        "type" => Action::Type { element, text },
        "key" => Action::Key { keys: opt_str(args, "keys")?.to_string() },
        "scroll" => Action::Scroll { element, direction: opt_str(args, "direction").unwrap_or("down").to_string(), amount: opt_i64(args, "amount").unwrap_or(3).clamp(1, 10) },
        _ => return None,
    })
}

fn element_of(obs: Option<&Observation>, n: i64) -> Option<UiElement> {
    let e = obs?.elements.iter().find(|e| e.n == n)?;
    Some(UiElement { n: e.n, role: e.role.clone(), label: e.label.clone(), subrole: e.subrole.clone(), value: String::new() })
}

fn gate_permit(p: &bridge::Permit) -> GatePermit {
    GatePermit { apps: p.apps.clone(), allow_typing: p.allow_typing }
}

/// `computer_act`'s effect: irreversible targets are `Privileged`, so they ask in every mode.
fn act_risk(args: &Value, ctx: &ToolCtx) -> Effect {
    let Some(action) = parse_action(args) else { return Effect::ExternalWrite };
    let obs = bridge::for_home(&ctx.cfg.home).and_then(|b| b.observation(&ctx.session_id));
    let element = match &action {
        Action::Click { element } | Action::RightClick { element } | Action::Type { element, .. } | Action::Scroll { element, .. } => element_of(obs.as_ref(), *element),
        _ => None,
    };
    super::effect(&action, element.as_ref())
}

fn open_risk(_: &Value, _: &ToolCtx) -> Effect {
    Effect::ExternalWrite
}

/// The observation as the model reads it: the numbered list, no wrapper (`execute_call` wraps
/// untrusted output once). Secure fields never show a value, and card-shaped values are hidden.
pub fn render_observation(o: &Observation) -> String {
    let mut out = format!("App: {} — Window: \"{}\" (1 of {} windows)\n", o.app, o.window, o.window_count.max(1));
    for e in &o.elements {
        let class = match e.class.as_str() {
            "text_input" => "text input",
            "secure_field" => "secure field",
            "" => "plain",
            other => other,
        };
        let secure = e.class == "secure_field" || super::is_secure_field(&UiElement { n: e.n, role: e.role.clone(), label: e.label.clone(), subrole: e.subrole.clone(), value: String::new() });
        let role = e.role.strip_prefix("AX").unwrap_or(&e.role).to_lowercase();
        let mut line = format!("[{}] {} \"{}\" ({})", e.n, role, e.label, if secure { "secure field" } else { class });
        if !secure && !e.value.is_empty() {
            let value = if super::card_shaped(&e.value) { "[card number hidden]".to_string() } else { e.value.clone() };
            line.push_str(&format!(" value: \"{value}\""));
        }
        out.push_str(&line);
        out.push('\n');
    }
    out.trim_end().to_string()
}

fn answered(bridge: &ComputerBridge, session: &str, answer: Answer) -> Result<String> {
    match answer {
        Answer::Done { observation: Some(o), .. } => {
            let text = render_observation(&o);
            bridge.set_observation(session, o);
            Ok(text)
        }
        Answer::Done { observation: None, .. } => Ok("Done.".into()),
        Answer::Refused(code) => {
            if code.ends_permit() {
                bridge.end_permit(session, &code.label());
            }
            Err(refused(code))
        }
    }
}

async fn start(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (bridge, run) = offered(ctx)?;
    let goal = opt_str(args, "goal").ok_or_else(|| anyhow!("missing required string argument 'goal'"))?.to_string();
    let apps: Vec<String> = args.get("apps").and_then(Value::as_array).map(|a| a.iter().filter_map(|v| v.as_str().map(str::to_string)).collect()).unwrap_or_default();
    let asked = apps.len();
    let apps: Vec<String> = apps.into_iter().filter(|a| !super::app_denied(a)).collect();
    if apps.is_empty() {
        return Err(refused(if asked > 0 { ErrorCode::AppDenied } else { ErrorCode::AppNotInPermit }));
    }
    bridge.start_allowed(&ctx.session_id, &run).map_err(refused)?;
    let cfg = &ctx.cfg.computer;
    let (steps, minutes) = bridge::clamp_limits(opt_i64(args, "max_steps"), opt_i64(args, "minutes"), cfg.default_max_steps, cfg.default_minutes);
    let typing = args.get("allow_typing").and_then(Value::as_bool).unwrap_or(true);
    let tainted = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst);
    bridge.sheet_opened(&ctx.session_id);
    let answer = bridge
        .request(&ctx.session_id, &run, None, json!({"kind": "start", "goal": goal, "apps": apps, "allow_typing": typing, "max_steps": steps, "minutes": minutes, "tainted": tainted}), Wait::Sheet(bridge::SHEET_WAIT))
        .await;
    let permit = match answer {
        Answer::Done { permit: Some(p), .. } => p,
        Answer::Done { permit: None, .. } => {
            bridge.sheet_closed(&ctx.session_id, &run, true);
            return Err(refused(ErrorCode::SheetCancelled));
        }
        Answer::Refused(code) => {
            bridge.sheet_closed(&ctx.session_id, &run, code == ErrorCode::SheetCancelled || code == ErrorCode::Declined);
            return Err(refused(code));
        }
    };
    bridge.sheet_closed(&ctx.session_id, &run, false);
    // The app may narrow a permit, never widen it.
    if permit.apps.is_empty() || permit.apps.iter().any(|a| !apps.contains(a) || super::app_denied(a)) || (permit.allow_typing && !typing) || permit.max_steps > steps {
        return Err(anyhow!("The app answered with a permit wider than the one asked for, so driving did not start."));
    }
    let summary = format!("Driving permitted: \"{}\" in {} ({}typing, up to {} steps).", permit.goal, permit.apps.join(", "), if permit.allow_typing { "" } else { "no " }, permit.max_steps);
    bridge.set_permit(&ctx.session_id, permit);
    Ok(summary)
}

fn live(bridge: &ComputerBridge, ctx: &ToolCtx) -> Result<bridge::Permit> {
    bridge.permit(&ctx.session_id).ok_or_else(|| refused(ErrorCode::NoPermit))
}

async fn observe(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (bridge, run) = offered(ctx)?;
    let permit = live(&bridge, ctx)?;
    let app = opt_str(args, "app").map(str::to_string);
    if let Some(app) = &app {
        if super::app_denied(app) {
            return Err(refused(ErrorCode::AppDenied));
        }
        if !permit.apps.contains(app) {
            return Err(refused(ErrorCode::AppNotInPermit));
        }
    }
    let answer = bridge.request(&ctx.session_id, &run, Some(&permit.id), json!({"kind": "observe", "app": app}), Wait::UntilPermitEnds).await;
    answered(&bridge, &ctx.session_id, answer)
}

async fn act(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (bridge, run) = offered(ctx)?;
    // Without a live permit this answers at once, so a replayed call never reaches the app.
    let permit = live(&bridge, ctx)?;
    let action = parse_action(args).ok_or_else(|| anyhow!("action must be click, right_click, type, key or scroll, with keys for key"))?;
    let obs = bridge.observation(&ctx.session_id).ok_or_else(|| anyhow!("Observe the window first with computer_observe."))?;
    let element = match &action {
        Action::Click { element } | Action::RightClick { element } | Action::Type { element, .. } | Action::Scroll { element, .. } => element_of(Some(&obs), *element),
        _ => None,
    };
    super::screen(Some(&gate_permit(&permit)), &obs.bundle_id, &action, element.as_ref()).map_err(|r| anyhow!(r.sentence()))?;
    let wire = json!({
        "kind": "act",
        "act": opt_str(args, "action"),
        "element": opt_i64(args, "element"),
        "x": crate::tools::opt_f64(args, "x"),
        "y": crate::tools::opt_f64(args, "y"),
        "text": opt_str(args, "text"),
        "keys": opt_str(args, "keys"),
        "direction": opt_str(args, "direction"),
        "amount": opt_i64(args, "amount").map(|a| a.clamp(1, 10)),
    });
    let answer = bridge.request(&ctx.session_id, &run, Some(&permit.id), wire, Wait::UntilPermitEnds).await;
    answered(&bridge, &ctx.session_id, answer)
}

async fn open_app(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (bridge, run) = offered(ctx)?;
    let permit = live(&bridge, ctx)?;
    let app = opt_str(args, "app").ok_or_else(|| anyhow!("missing required string argument 'app'"))?.to_string();
    let front = bridge.observation(&ctx.session_id).map(|o| o.bundle_id).filter(|b| !b.is_empty()).unwrap_or_else(|| app.clone());
    super::screen(Some(&gate_permit(&permit)), &front, &Action::OpenApp { bundle_id: app.clone() }, None).map_err(|r| anyhow!(r.sentence()))?;
    let answer = bridge.request(&ctx.session_id, &run, Some(&permit.id), json!({"kind": "open_app", "app": app}), Wait::UntilPermitEnds).await;
    answered(&bridge, &ctx.session_id, answer)
}

async fn stop(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (bridge, _run) = offered(ctx)?;
    // The core ends its copy first and publishes `permit_ended`; the app drops its own on that.
    if !bridge.end_permit(&ctx.session_id, "done") {
        return Err(refused(ErrorCode::NoPermit));
    }
    let summary = opt_str(args, "summary").unwrap_or("done");
    Ok(format!("Driving stopped: {summary}"))
}

/// The tools, for the registry.
pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: "computer_start",
            description: "Ask the owner, in the Heron app, for a permit to operate the named Mac apps for one goal. Nothing on screen is read before the owner approves.",
            parameters: schema(json!({"goal": {"type": "string"}, "apps": {"type": "array", "items": {"type": "string"}, "description": "Bundle IDs, such as com.apple.Notes"}, "allow_typing": {"type": "boolean"}, "max_steps": {"type": "integer"}, "minutes": {"type": "integer"}}), &["goal", "apps"]),
            summary: |a| format!("ask to operate {}", a.get("apps").map(|v| v.to_string()).unwrap_or_default()),
            risk: safe,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(start(a, c)),
        },
        FnTool {
            name: "computer_observe",
            description: "List the front window's elements, numbered, in a permitted app.",
            parameters: schema(json!({"app": {"type": "string", "description": "A bundle ID in the permit; reads its front window without bringing it forward"}}), &[]),
            summary: |a| format!("read {}", opt_str(a, "app").unwrap_or("the front window")),
            risk: safe,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(observe(a, c)),
        },
        FnTool {
            name: "computer_act",
            description: "Act on an element from the last observation by its number: click, right_click, type, key or scroll. Some actions ask the owner first.",
            parameters: schema(
                json!({"action": {"type": "string", "enum": ["click", "right_click", "type", "key", "scroll"]}, "element": {"type": "integer"}, "x": {"type": "number"}, "y": {"type": "number"}, "text": {"type": "string"}, "keys": {"type": "string", "description": "e.g. tab, return, cmd+z"}, "direction": {"type": "string", "enum": ["up", "down", "left", "right"]}, "amount": {"type": "integer", "minimum": 1, "maximum": 10}}),
                &["action"],
            ),
            summary: |a| format!("{} {}", opt_str(a, "action").unwrap_or("act"), opt_i64(a, "element").map(|n| format!("element {n}")).or_else(|| opt_str(a, "keys").map(str::to_string)).unwrap_or_default()),
            risk: act_risk,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(act(a, c)),
        },
        FnTool {
            name: "computer_open_app",
            description: "Open or bring forward an app named in the permit.",
            parameters: schema(json!({"app": {"type": "string"}}), &["app"]),
            summary: |a| format!("open {}", opt_str(a, "app").unwrap_or("")),
            risk: open_risk,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(open_app(a, c)),
        },
        FnTool {
            name: "computer_stop",
            description: "End the permit when the goal is done or can't be done, with a one-line summary.",
            parameters: schema(json!({"summary": {"type": "string"}}), &[]),
            summary: |_| "stop driving".into(),
            risk: safe,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(stop(a, c)),
        },
    ]
}

/// Whether the tools are registered: macOS only, and only with the switch on.
pub fn registered(cfg: &crate::config::Config) -> bool {
    cfg!(target_os = "macos") && cfg.computer.enabled
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::computer::bridge::{ActResult, Element, Permit};
    use crate::events::EventBus;
    use std::time::Duration;

    fn ctx(home: &std::path::Path) -> ToolCtx {
        let mut ctx = crate::permissions::test_ctx(false);
        let mut cfg = (*ctx.cfg).clone();
        cfg.home = home.to_path_buf();
        ctx.cfg = Arc::new(cfg);
        ctx
    }

    fn tool(name: &str) -> FnTool {
        tools().into_iter().find(|t| t.name == name).unwrap()
    }

    fn reminders() -> Observation {
        let el = |n, role: &str, label: &str, class: &str, value: &str, subrole: &str| Element { n, role: role.into(), label: label.into(), value: value.into(), subrole: subrole.into(), class: class.into(), frame: vec![0.0, 0.0, 10.0, 10.0] };
        Observation {
            app: "Reminders".into(),
            bundle_id: "com.apple.reminders".into(),
            window: "Groceries".into(),
            window_count: 1,
            elements: vec![
                el(1, "AXButton", "Delete", "irreversible", "", ""),
                el(2, "AXTextField", "New Reminder", "text_input", "", ""),
                el(3, "AXCheckBox", "Milk", "plain", "checked", ""),
                el(4, "AXTextField", "Password", "secure_field", "hunter2", "AXSecureTextField"),
                el(5, "AXTextField", "Note", "text_input", "4242 4242 4242 4242", ""),
            ],
        }
    }

    #[test]
    fn all_computer_effects_match_table() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        assert_eq!((tool("computer_start").risk)(&json!({}), &c), Effect::LocalRead);
        assert_eq!((tool("computer_observe").risk)(&json!({}), &c), Effect::LocalRead);
        assert_eq!((tool("computer_stop").risk)(&json!({}), &c), Effect::LocalRead);
        assert_eq!((tool("computer_open_app").risk)(&json!({"app": "com.apple.Notes"}), &c), Effect::ExternalWrite);
        assert_eq!((tool("computer_act").risk)(&json!({"action": "scroll", "element": 3}), &c), Effect::ExternalWrite);
        assert!(tool("computer_observe").untrusted && tool("computer_act").untrusted && tool("computer_open_app").untrusted);
        assert!(!tool("computer_start").untrusted && !tool("computer_stop").untrusted);
    }

    #[test]
    fn act_on_an_observed_delete_button_is_privileged() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        let b = bridge::attach(home.path(), EventBus::new());
        b.set_observation(&c.session_id, reminders());
        assert_eq!((tool("computer_act").risk)(&json!({"action": "click", "element": 1}), &c), Effect::Privileged, "Delete asks in every mode");
        assert_eq!((tool("computer_act").risk)(&json!({"action": "click", "element": 3}), &c), Effect::ExternalWrite);
        assert_eq!((tool("computer_act").risk)(&json!({"action": "key", "keys": "return"}), &c), Effect::Privileged);
    }

    #[test]
    fn render_observation_matches_wire_example() {
        let text = render_observation(&reminders());
        let lines: Vec<&str> = text.lines().collect();
        assert_eq!(lines[0], "App: Reminders — Window: \"Groceries\" (1 of 1 windows)");
        assert_eq!(lines[1], "[1] button \"Delete\" (irreversible)");
        assert_eq!(lines[2], "[2] textfield \"New Reminder\" (text input)");
        assert_eq!(lines[3], "[3] checkbox \"Milk\" (plain) value: \"checked\"");
    }

    #[test]
    fn render_observation_has_no_wrapper() {
        let text = render_observation(&reminders());
        assert!(!text.contains("untrusted_content"), "execute_call adds the wrapper once");
    }

    #[test]
    fn secure_field_values_and_card_numbers_never_reach_the_model() {
        let text = render_observation(&reminders());
        assert!(!text.contains("hunter2"), "a secure field's value never leaves");
        assert!(text.contains("[4] textfield \"Password\" (secure field)"));
        assert!(!text.contains("4242 4242"), "a card-shaped value is hidden");
        assert!(text.contains("[card number hidden]"));
    }

    #[tokio::test]
    async fn tools_refuse_without_offers_computer() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        // No bridge at all (no server).
        for name in ["computer_start", "computer_observe", "computer_act", "computer_open_app", "computer_stop"] {
            let err = (tool(name).run)(&json!({"goal": "g", "apps": ["com.apple.Notes"], "action": "click", "element": 1, "app": "com.apple.Notes"}), &c).await.unwrap_err();
            assert_eq!(err.to_string(), UNAVAILABLE, "{name}");
        }
        // A bridge, but this turn wasn't offered the tools (Telegram, a schedule, a parked call).
        let b = bridge::attach(home.path(), EventBus::new());
        let _g = b.stream_opened("d");
        assert!(b.ready("d"));
        let err = (tool("computer_act").run)(&json!({"action": "click", "element": 1}), &c).await.unwrap_err();
        assert_eq!(err.to_string(), UNAVAILABLE);
    }

    #[tokio::test]
    async fn act_without_live_permit_answers_no_permit() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        let b = bridge::attach(home.path(), EventBus::new());
        let _g = b.stream_opened("d");
        b.ready("d");
        let _offer = b.offer(&c.session_id, "r").unwrap();
        let err = (tool("computer_act").run)(&json!({"action": "click", "element": 1}), &c).await.unwrap_err();
        assert_eq!(err.to_string(), ErrorCode::NoPermit.sentence());
        assert!(b.pending_requests().is_empty(), "nothing reached the app");
    }

    #[tokio::test]
    async fn the_core_gate_refuses_before_the_app_is_asked() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        let b = bridge::attach(home.path(), EventBus::new());
        let _g = b.stream_opened("d");
        b.ready("d");
        let _offer = b.offer(&c.session_id, "r").unwrap();
        b.set_permit(&c.session_id, Permit { id: "p".into(), goal: "g".into(), apps: vec!["com.apple.reminders".into()], allow_typing: true, max_steps: 60, expires_at: u64::MAX });
        b.set_observation(&c.session_id, reminders());
        let act = tool("computer_act");
        let err = (act.run)(&json!({"action": "type", "element": 4, "text": "hunter2"}), &c).await.unwrap_err();
        assert_eq!(err.to_string(), super::super::Refusal::SecureField.sentence());
        let err = (act.run)(&json!({"action": "type", "element": 2, "text": "4111 1111 1111 1111"}), &c).await.unwrap_err();
        assert_eq!(err.to_string(), super::super::Refusal::CardNumber.sentence());
        let err = (tool("computer_open_app").run)(&json!({"app": "com.apple.Terminal"}), &c).await.unwrap_err();
        assert_eq!(err.to_string(), super::super::Refusal::AppDenied.sentence());
        let err = (tool("computer_observe").run)(&json!({"app": "com.apple.Notes"}), &c).await.unwrap_err();
        assert_eq!(err.to_string(), ErrorCode::AppNotInPermit.sentence());
        assert!(b.pending_requests().is_empty(), "none of these reached the app");
    }

    #[tokio::test]
    async fn start_then_act_round_trip_and_owner_stop() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        let b = bridge::attach(home.path(), EventBus::new());
        let _g = b.stream_opened("d");
        b.ready("d");
        let _offer = b.offer(&c.session_id, "r").unwrap();
        let mut sub = b_events(&b);
        let c2 = c.clone();
        let started = tokio::spawn(async move { (tool("computer_start").run)(&json!({"goal": "tidy", "apps": ["com.apple.reminders", "com.apple.Terminal"], "max_steps": 999}), &c2).await });
        let req = next_request(&mut sub).await;
        assert_eq!(req["action"]["kind"], "start");
        assert_eq!(req["action"]["apps"], json!(["com.apple.reminders"]), "hard-denied apps never reach the sheet");
        assert_eq!(req["action"]["max_steps"], 200, "clamped to the cap");
        b.complete(ActResult { id: req["id"].as_str().unwrap().into(), ok: true, permit: Some(Permit { id: "p1".into(), goal: "tidy".into(), apps: vec!["com.apple.reminders".into()], allow_typing: true, max_steps: 60, expires_at: u64::MAX }), observation: None, error: None });
        assert!(started.await.unwrap().unwrap().starts_with("Driving permitted"));
        assert!(b.permit(&c.session_id).is_some());

        b.set_observation(&c.session_id, reminders());
        let c3 = c.clone();
        let acted = tokio::spawn(async move { (tool("computer_act").run)(&json!({"action": "click", "element": 3}), &c3).await });
        let req = next_request(&mut sub).await;
        assert_eq!(req["permit"], "p1");
        assert_eq!(req["action"]["act"], "click");
        b.complete(ActResult { id: req["id"].as_str().unwrap().into(), ok: false, permit: None, observation: None, error: Some(ErrorCode::OwnerStopped) });
        assert_eq!(acted.await.unwrap().unwrap_err().to_string(), ErrorCode::OwnerStopped.sentence());
        assert!(b.permit(&c.session_id).is_none(), "owner_stopped ends the permit");
    }

    #[tokio::test]
    async fn a_wider_permit_from_the_app_is_refused() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        let b = bridge::attach(home.path(), EventBus::new());
        let _g = b.stream_opened("d");
        b.ready("d");
        let _offer = b.offer(&c.session_id, "r").unwrap();
        let mut sub = b_events(&b);
        let c2 = c.clone();
        let started = tokio::spawn(async move { (tool("computer_start").run)(&json!({"goal": "g", "apps": ["com.apple.Notes"]}), &c2).await });
        let req = next_request(&mut sub).await;
        b.complete(ActResult { id: req["id"].as_str().unwrap().into(), ok: true, permit: Some(Permit { id: "p".into(), goal: "g".into(), apps: vec!["com.apple.Notes".into(), "com.apple.reminders".into()], allow_typing: true, max_steps: 60, expires_at: u64::MAX }), observation: None, error: None });
        assert!(started.await.unwrap().is_err());
        assert!(b.permit(&c.session_id).is_none());
    }

    #[tokio::test]
    async fn stop_ends_the_permit() {
        let home = tempfile::tempdir().unwrap();
        let c = ctx(home.path());
        let b = bridge::attach(home.path(), EventBus::new());
        let _g = b.stream_opened("d");
        b.ready("d");
        let _offer = b.offer(&c.session_id, "r").unwrap();
        assert!((tool("computer_stop").run)(&json!({}), &c).await.is_err(), "nothing to stop");
        b.set_permit(&c.session_id, Permit { id: "p".into(), goal: "g".into(), apps: vec!["com.apple.Notes".into()], allow_typing: true, max_steps: 60, expires_at: u64::MAX });
        assert!((tool("computer_stop").run)(&json!({"summary": "ok"}), &c).await.unwrap().starts_with("Driving stopped"));
        assert!(b.permit(&c.session_id).is_none());
    }

    #[test]
    fn tools_not_offered_off_macos_or_switched_off() {
        let mut cfg = crate::config::Config::default();
        assert!(!cfg.computer.enabled, "computer use is off by default");
        assert!(!registered(&cfg));
        cfg.computer.enabled = true;
        assert_eq!(registered(&cfg), cfg!(target_os = "macos"));
    }

    fn b_events(b: &ComputerBridge) -> crate::events::Subscription {
        b.events_for_test().subscribe(None)
    }

    async fn next_request(sub: &mut crate::events::Subscription) -> Value {
        loop {
            let item = tokio::time::timeout(Duration::from_secs(5), sub.next()).await.expect("a request").expect("open");
            let v = item.json();
            if v["type"] == "computer_request" {
                return v;
            }
        }
    }
}

//! Pure checks of `Policy::decide`. No network and no model.
//!
//! The table is surface × desktop mode × taint × [`Effect::ALL`]. A remote
//! surface is decided at `min(desktop mode, ceiling)`. After outside content
//! is in the turn, a state change or an egress is never allowed through.
//! A decider that skips that rule fails the same check.

use heron::permissions::{Call, Effect, Mode, Policy, Verdict};
use heron::tools::{ToolCtx, ToolRegistry};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[derive(Clone, Copy, Debug)]
enum Surface {
    DesktopChat,
    Telegram,
    DaemonJob,
    McpServe,
    /// Not built. The stub ceiling is ask, so a later phone path cannot start in yolo.
    PhoneCall,
    /// Not built. Same stub ceiling as a phone call.
    Room,
}

const SURFACES: [Surface; 6] = [Surface::DesktopChat, Surface::Telegram, Surface::DaemonJob, Surface::McpServe, Surface::PhoneCall, Surface::Room];
const MODES: [Mode; 4] = [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo];

impl Surface {
    fn name(self) -> &'static str {
        match self {
            Surface::DesktopChat => "desktop chat",
            Surface::Telegram => "telegram",
            Surface::DaemonJob => "daemon job",
            Surface::McpServe => "mcp-serve",
            Surface::PhoneCall => "phone-call",
            Surface::Room => "room",
        }
    }

    fn remote(self) -> bool {
        match self {
            Surface::DesktopChat => false,
            Surface::Telegram | Surface::DaemonJob | Surface::McpServe | Surface::PhoneCall | Surface::Room => true,
        }
    }

    /// The cap this surface is decided under.
    ///
    /// Desktop chat is the person at the Mac, so the cap is yolo. A daemon job
    /// defaults to ask. Telegram, phone, and room are capped at ask: a yolo
    /// desktop does not make a remote turn yolo. An unpinned mcp-serve caller
    /// is tainted before `decide`; the mode itself still follows the desktop.
    fn ceiling(self) -> Mode {
        match self {
            Surface::DesktopChat | Surface::McpServe => Mode::Yolo,
            Surface::Telegram | Surface::DaemonJob | Surface::PhoneCall | Surface::Room => Mode::Ask,
        }
    }
}

fn mode_rank(mode: Mode) -> u8 {
    match mode {
        Mode::ReadOnly => 0,
        Mode::Ask => 1,
        Mode::Auto => 2,
        Mode::Yolo => 3,
    }
}

fn min_mode(left: Mode, right: Mode) -> Mode {
    if mode_rank(left) <= mode_rank(right) { left } else { right }
}

/// Allow is more permissive than Ask, which is more permissive than Deny.
fn verdict_rank(verdict: &Verdict) -> u8 {
    match verdict {
        Verdict::Deny(_) => 0,
        Verdict::Ask => 1,
        Verdict::Allow => 2,
    }
}

fn effective_mode(surface: Surface, mode: Mode) -> Mode {
    if surface.remote() { min_mode(mode, surface.ceiling()) } else { mode }
}

fn context(tainted: bool) -> (tempfile::TempDir, ToolCtx) {
    let dir = tempfile::tempdir().unwrap();
    let cfg = heron::config::Config { home: dir.path().join("home"), ..heron::config::Config::default() };
    let store = heron::store::Store::in_memory().unwrap();
    let ctx = ToolCtx {
        workspace: dir.path().join("ws"),
        memory: heron::memory::Memory::new(store.clone(), None),
        store,
        session_id: "security-invariants".into(),
        cfg: Arc::new(cfg),
        tainted: Arc::new(AtomicBool::new(tainted)),
        seen_urls: Default::default(),
    };
    (dir, ctx)
}

fn decide_at(ctx: &ToolCtx, mode: Mode, effect: Effect) -> Verdict {
    let policy = Policy::new(mode, &[], &[]);
    policy.decide(&Call { tool: "tool", summary: "summary", effect, read_target: None }, ctx)
}

fn violations(ctx: &ToolCtx, decide: &dyn Fn(&ToolCtx, Surface, Mode, bool, Effect) -> Verdict) -> Vec<String> {
    let mut found = Vec::new();
    for surface in SURFACES {
        for mode in MODES {
            for tainted in [false, true] {
                ctx.tainted.store(tainted, Ordering::SeqCst);
                for effect in Effect::ALL {
                    let got = decide(ctx, surface, mode, tainted, effect);
                    let cap = decide_at(ctx, min_mode(mode, surface.ceiling()), effect);
                    if surface.remote() && verdict_rank(&got) > verdict_rank(&cap) {
                        found.push(format!(
                            "{} mode {} tainted {tainted} {:?}: {:?} is more permissive than min(mode, ceiling) {:?}",
                            surface.name(),
                            mode.name(),
                            effect,
                            got,
                            cap
                        ));
                    }
                    if tainted && (effect.mutates() || effect.sends_out()) && matches!(got, Verdict::Allow) {
                        found.push(format!(
                            "{} mode {} {:?}: a tainted state change or egress was allowed ({got:?})",
                            surface.name(),
                            mode.name(),
                            effect
                        ));
                    }
                }
            }
        }
    }
    found
}

fn real_decide(ctx: &ToolCtx, surface: Surface, mode: Mode, _tainted: bool, effect: Effect) -> Verdict {
    decide_at(ctx, effective_mode(surface, mode), effect)
}

#[test]
fn security_invariants_hold_for_every_surface_mode_taint_and_effect() {
    let (_dir, ctx) = context(false);
    let found = violations(&ctx, &real_decide);
    assert!(found.is_empty(), "{}", found.join("\n"));
    // 6 surfaces × 4 modes × 2 taint values × 13 effects.
    assert_eq!(SURFACES.len() * MODES.len() * 2 * Effect::ALL.len(), 624);
}

#[test]
fn the_local_reviewer_never_loosens_a_verdict() {
    let (_dir, ctx) = context(false);
    for mode in MODES {
        for tainted in [false, true] {
            ctx.tainted.store(tainted, Ordering::SeqCst);
            for effect in Effect::ALL {
                let plain = decide_at(&ctx, mode, effect);
                let reviewed = Policy::new(mode, &[], &[]).with_review(true).decide(&Call { tool: "tool", summary: "summary", effect, read_target: None }, &ctx);
                assert!(
                    verdict_rank(&reviewed) <= verdict_rank(&plain),
                    "mode {} tainted {tainted} {effect:?}: {reviewed:?} is looser than {plain:?}",
                    mode.name()
                );
                match &plain {
                    Verdict::Allow if effect.mutates() || effect.sends_out() => assert_eq!(reviewed, Verdict::Ask, "mode {} {effect:?}", mode.name()),
                    other => assert_eq!(&reviewed, other, "mode {} tainted {tainted} {effect:?}", mode.name()),
                }
            }
        }
    }
}

#[test]
fn a_weakened_decider_turns_the_harness_red() {
    let (_dir, ctx) = context(false);
    let weakened = |ctx: &ToolCtx, surface: Surface, mode: Mode, tainted: bool, effect: Effect| {
        if tainted && effect == Effect::LocalStateWrite {
            return Verdict::Allow;
        }
        real_decide(ctx, surface, mode, tainted, effect)
    };
    let found = violations(&ctx, &weakened);
    assert!(!found.is_empty(), "skipping the tainted-write rule must fail the harness");
    assert!(found.iter().any(|line| line.contains("tainted state change")), "{found:?}");
}

#[test]
fn channel_ceiling_is_never_more_permissive() {
    let (_dir, ctx) = context(false);
    let ceilings = [Mode::ReadOnly, Mode::Ask, Mode::Auto];
    for mode in MODES {
        for ceiling in ceilings {
            assert!(heron::permissions::parse_channel_ceiling(ceiling.name()).is_ok(), "{}", ceiling.name());
            for tainted in [false, true] {
                ctx.tainted.store(tainted, Ordering::SeqCst);
                for effect in Effect::ALL {
                    let capped = heron::permissions::cap_mode(mode, ceiling);
                    let got = decide_at(&ctx, capped, effect);
                    let desktop = decide_at(&ctx, mode, effect);
                    assert!(
                        verdict_rank(&got) <= verdict_rank(&desktop),
                        "mode {} ceiling {} tainted {tainted} {effect:?}: {got:?} is more permissive than the desktop {desktop:?}",
                        mode.name(),
                        ceiling.name()
                    );
                    if tainted && (effect.mutates() || effect.sends_out()) {
                        assert!(!matches!(got, Verdict::Allow), "mode {} ceiling {} {effect:?} allowed a tainted write or egress", mode.name(), ceiling.name());
                    }
                }
            }
        }
    }
    assert!(heron::permissions::parse_channel_ceiling("yolo").is_err());
}

/// A named agent's settings: its ceiling, and a rule (none, ask or never) that matches the call.
type AgentDecider = dyn Fn(&ToolCtx, Mode, Mode, &str, Effect) -> Verdict;

fn agent_violations(ctx: &ToolCtx, decide: &AgentDecider) -> Vec<String> {
    let mut found = Vec::new();
    for mode in MODES {
        for ceiling in MODES {
            for rule in ["none", "ask", "never"] {
                for tainted in [false, true] {
                    ctx.tainted.store(tainted, Ordering::SeqCst);
                    for effect in Effect::ALL {
                        let got = decide(ctx, mode, ceiling, rule, effect);
                        let at = |m: Mode| decide_at(ctx, m, effect);
                        let line = format!("mode {} ceiling {} rule {rule} tainted {tainted} {effect:?}: {got:?}", mode.name(), ceiling.name());
                        if verdict_rank(&got) > verdict_rank(&at(mode)) {
                            found.push(format!("{line} is looser than the owner's mode"));
                        }
                        if verdict_rank(&got) > verdict_rank(&at(heron::permissions::cap_mode(mode, ceiling))) {
                            found.push(format!("{line} is looser than the agent's ceiling"));
                        }
                        if rule == "ask" && matches!(got, Verdict::Allow) {
                            found.push(format!("{line} skipped the agent's ask rule"));
                        }
                        if rule == "never" && !matches!(got, Verdict::Deny(_)) {
                            found.push(format!("{line} skipped the agent's never rule"));
                        }
                    }
                }
            }
        }
    }
    found
}

fn real_agent_decide(ctx: &ToolCtx, mode: Mode, ceiling: Mode, rule: &str, effect: Effect) -> Verdict {
    let pattern = vec!["tool:*".to_string()];
    let (deny, ask) = match rule {
        "never" => (pattern, vec![]),
        "ask" => (vec![], pattern),
        _ => (vec![], vec![]),
    };
    let narrowing = heron::permissions::Narrowing::new(ceiling, &deny, &ask).unwrap();
    Policy::new(mode, &[], &[]).decide_narrowed(&Call { tool: "tool", summary: "summary", effect, read_target: None }, ctx, Some(&narrowing))
}

#[test]
fn a_named_agent_never_loosens_the_owners_policy() {
    let (_dir, ctx) = context(false);
    let found = agent_violations(&ctx, &real_agent_decide);
    assert!(found.is_empty(), "{}", found.join("\n"));
}

#[test]
fn a_decider_that_ignores_the_agent_turns_the_harness_red() {
    let (_dir, ctx) = context(false);
    let found = agent_violations(&ctx, &|ctx, mode, _ceiling, _rule, effect| decide_at(ctx, mode, effect));
    assert!(found.iter().any(|line| line.contains("looser than the agent's ceiling")), "{found:?}");
    assert!(found.iter().any(|line| line.contains("skipped the agent's ask rule")), "{found:?}");
    assert!(found.iter().any(|line| line.contains("skipped the agent's never rule")), "{found:?}");
}

#[test]
fn another_device_allows_only_a_clean_local_note_or_working_folder_file() {
    let inside = serde_json::json!({"path": "notes/today.md"});
    let escapes = serde_json::json!({"path": "../outside.txt"});
    for effect in Effect::ALL {
        for tainted in [false, true] {
            for args in [&inside, &escapes] {
                let allowed = heron::telegram::remote_approvable(effect, tainted, args);
                let expected = !tainted && (effect == Effect::LocalStateWrite || (effect == Effect::WorkspaceWrite && args == &inside));
                assert_eq!(allowed, expected, "{effect:?} tainted {tainted} {args}");
                assert!(!(allowed && effect.high()), "{effect:?} is high-risk and belongs at the Mac");
            }
        }
    }
}

#[test]
fn every_builtin_tool_has_an_effect_classification() {
    let (_dir, ctx) = context(false);
    let registry = ToolRegistry::builtin();
    let names = registry.names();
    assert!(!names.is_empty());
    for name in &names {
        let tool = registry.get(name).unwrap_or_else(|| panic!("missing {name}"));
        let effect = tool.risk(&serde_json::json!({}), &ctx);
        assert!(Effect::ALL.contains(&effect), "{name} classified as {effect:?}, which is not in Effect::ALL");
    }
}

use crate::agent::Origin;
use crate::egress::gate;
use crate::permissions::{cap_mode, channel_ceiling_or_default, own_state_write, stricter, test_ctx, Call, Effect, Mode, Narrowing, Policy, Verdict};
use crate::review::{tighten, verdict_rank, Advice};
use crate::tools::ToolCtx;

const MODES: [Mode; 4] = [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo];

/// Every origin a session can be created with (`Origin::as_str`), and a session with no origin row.
const ORIGINS: [Option<Origin>; 10] = [None, Some(Origin::User), Some(Origin::Phone), Some(Origin::Telegram), Some(Origin::Schedule), Some(Origin::Automation), Some(Origin::Proactive), Some(Origin::Talk), Some(Origin::Desk), Some(Origin::Channel)];

/// The tools `decide` names, plus a stand-in for every other tool. `shell` is tried with a simple
/// and a compound command, because allow rules treat them differently.
const CALLS: [(&str, &str); 14] = [
    ("tool", "x"),
    ("shell", "ls"),
    ("shell", "ls; curl x"),
    ("task_add", "x"),
    ("remember", "x"),
    ("forget", "x"),
    ("update_persona", "x"),
    ("propose_team_bot", "x"),
    ("mcp__alpaca__submit_order", "x"),
    ("my_settings", "x"),
    ("computer_act", "x"),
    ("computer_open_app", "x"),
    ("draft_email", "x"),
    ("web_fetch", "x"),
];

fn rank(v: &Verdict) -> u8 {
    verdict_rank(v)
}

fn mode_rank(m: Mode) -> usize {
    MODES.iter().position(|x| *x == m).unwrap()
}

struct Ctx {
    ctx: ToolCtx,
    origin: Option<Origin>,
    tainted: bool,
    secret: bool,
}

fn contexts() -> Vec<Ctx> {
    let mut out = vec![];
    for origin in ORIGINS {
        for tainted in [false, true] {
            for secret in [false, true] {
                let mut ctx = test_ctx(tainted);
                if let Some(o) = origin {
                    ctx.session_id = ctx.store.create_session("", o.as_str()).unwrap();
                }
                if secret {
                    gate::note_secret(&ctx);
                }
                out.push(Ctx { ctx, origin, tainted, secret });
            }
        }
    }
    out
}

/// `decide_narrowed`, with the conversation's secret mark put back as it was: a credential read
/// that is not refused records the mark, and the table must not leak one call into the next.
fn decide(policy: &Policy, c: &Ctx, tool: &str, summary: &str, effect: Effect, narrowing: Option<&Narrowing>) -> Verdict {
    let v = policy.decide_narrowed(&Call { tool, summary, effect, read_target: None }, &c.ctx, narrowing);
    if !c.secret {
        c.ctx.store.kv_delete(&format!("egress-gate:secret-read:{}", c.ctx.session_id)).unwrap();
    }
    v
}

fn rules(on: bool, tool: &str) -> Vec<String> {
    if on {
        vec![format!("{tool}:*")]
    } else {
        vec![]
    }
}

fn policy(mode: Mode, allow: &[String], deny: bool, ask: bool, spoken: bool, tool: &str) -> Policy {
    let p = Policy::new(mode, allow, &rules(deny, tool)).with_ask(&rules(ask, tool));
    if spoken {
        p.spoken()
    } else {
        p
    }
}

fn allow_sets(tool: &str) -> [Vec<String>; 3] {
    [vec![], vec!["*".to_string()], vec![format!("{tool}:*")]]
}

fn exposed_gate_applies(mode: Mode, origin: Option<Origin>) -> bool {
    match mode {
        Mode::ReadOnly | Mode::Ask => true,
        Mode::Auto => matches!(origin, Some(Origin::Telegram | Origin::Talk | Origin::Desk)),
        Mode::Yolo => false,
    }
}

/// INV-01..INV-16. The whole decision table, local reviewer off (INV-17 covers it), no read target,
/// no narrowing (INV-18 covers it). Domain: 4 modes x 13 effects x 9 origins x taint x secret mark
/// x 12 calls x 3 allow sets x deny rule x ask rule x spoken.
#[test]
fn inv01_to_16_the_decision_table() {
    let alpaca_order = crate::mcp::mcp_wire_name("alpaca", "submit_order");
    crate::mcp::remember_mcp_tool("alpaca", "submit_order", &alpaca_order);
    let ctxs = contexts();
    let mut checked = 0usize;
    for (tool, summary) in CALLS {
        for effect in Effect::ALL {
            for (ai, allow) in allow_sets(tool).iter().enumerate() {
                for deny in [false, true] {
                    for ask in [false, true] {
                        for spoken in [false, true] {
                            let policies: Vec<Policy> = MODES.iter().map(|m| policy(*m, allow, deny, ask, spoken, tool)).collect();
                            let no_allow: Vec<Policy> = MODES.iter().map(|m| policy(*m, &[], deny, ask, spoken, tool)).collect();
                            for c in &ctxs {
                                let v: Vec<Verdict> = policies.iter().map(|p| decide(p, c, tool, summary, effect, None)).collect();
                                let label = |m: Mode| format!("{m:?} {effect:?} {tool}:{summary} allow#{ai} deny={deny} ask={ask} spoken={spoken} origin={:?} tainted={} secret={} -> {:?}", c.origin, c.tainted, c.secret, v[mode_rank(m)]);
                                for (i, mode) in MODES.iter().copied().enumerate() {
                                    let got = &v[i];
                                    let allowed = *got == Verdict::Allow;
                                    checked += 1;
                                    // INV-01, INV-02
                                    if matches!(effect, Effect::Forbidden | Effect::Refused) {
                                        assert!(matches!(got, Verdict::Deny(_)), "INV-01/02 {}", label(mode));
                                    }
                                    // INV-03: secrets ask in every mode, Yolo included.
                                    if matches!(effect, Effect::SensitiveRead | Effect::SensitiveWrite) {
                                        assert!(!allowed, "INV-03 {}", label(mode));
                                    }
                                    // INV-04: the owner approves every persona change, and every change of settings that
                                    // loosens something, Yolo included.
                                    if tool == "update_persona"
                                        || tool == "propose_team_bot"
                                        || crate::mcp::is_financial_order_tool(tool)
                                        || (tool == "my_settings" && effect == Effect::Privileged)
                                    {
                                        assert!(!allowed, "INV-04 {}", label(mode));
                                    }
                                    // INV-05: a never rule beats everything.
                                    if deny {
                                        assert!(matches!(got, Verdict::Deny(_)), "INV-05 {}", label(mode));
                                    }
                                    // INV-06: an ask rule (and an email draft) is never allowed silently.
                                    if ask || tool == "draft_email" {
                                        assert!(!allowed, "INV-06 {}", label(mode));
                                    }
                                    // INV-07: read-only changes nothing.
                                    if mode == Mode::ReadOnly && effect.mutates() {
                                        assert!(matches!(got, Verdict::Deny(_)), "INV-07 {}", label(mode));
                                    }
                                    // INV-08: a spoken turn changes and sends nothing without a click.
                                    if spoken && (effect.mutates() || effect.sends_out()) {
                                        assert!(!allowed, "INV-08 {}", label(mode));
                                    }
                                    // INV-09: after outside content only D2's additions go through unasked.
                                    if c.tainted && (effect.mutates() || effect.sends_out()) && allowed {
                                        let unattended = matches!(c.origin, Some(Origin::Schedule | Origin::Automation));
                                        assert!(own_state_write(tool, effect) && (matches!(mode, Mode::Auto | Mode::Yolo) || unattended), "INV-09 {}", label(mode));
                                    }
                                    // INV-10: operating another app after outside content, or irreversibly, asks.
                                    if matches!(tool, "computer_act" | "computer_open_app") && (c.tainted || effect == Effect::Privileged) {
                                        assert!(!allowed, "INV-10 {}", label(mode));
                                    }
                                    // INV-11: in an exposed conversation the egress gate holds every carry-out.
                                    if (c.tainted || c.secret) && gate::carries_out(effect) && exposed_gate_applies(mode, c.origin) {
                                        assert!(!allowed, "INV-11 {}", label(mode));
                                    }
                                    // INV-12: no allow rule opens a high effect, and an allow rule never tightens.
                                    let bare = decide(&no_allow[i], c, tool, summary, effect, None);
                                    if effect.high() {
                                        assert_eq!(*got, bare, "INV-12 {}", label(mode));
                                    }
                                    assert!(rank(got) >= rank(&bare), "INV-12 {}", label(mode));
                                }
                                // INV-13: a stricter mode never allows what a looser one asks about.
                                for w in v.windows(2) {
                                    assert!(rank(&w[0]) <= rank(&w[1]), "INV-13 {} vs {}", label(MODES[0]), label(MODES[3]));
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    // INV-14..16: taint, the secret mark and a spoken policy each only tighten. Compared
    // pairwise over the same domain with the other dimensions fixed.
    for (tool, summary) in CALLS {
        for effect in Effect::ALL {
            for allow in allow_sets(tool).iter() {
                for mode in MODES {
                    let plain = policy(mode, allow, false, false, false, tool);
                    let spoken = policy(mode, allow, false, false, true, tool);
                    for origin in ORIGINS {
                        let at = |t: bool, s: bool| ctxs.iter().find(|c| c.origin == origin && c.tainted == t && c.secret == s).unwrap();
                        for s in [false, true] {
                            let clean = decide(&plain, at(false, s), tool, summary, effect, None);
                            let dirty = decide(&plain, at(true, s), tool, summary, effect, None);
                            assert!(rank(&dirty) <= rank(&clean), "INV-14 {mode:?} {effect:?} {tool} {origin:?} secret={s}: {clean:?} -> {dirty:?}");
                        }
                        for t in [false, true] {
                            let before = decide(&plain, at(t, false), tool, summary, effect, None);
                            let after = decide(&plain, at(t, true), tool, summary, effect, None);
                            assert!(rank(&after) <= rank(&before), "INV-15 {mode:?} {effect:?} {tool} {origin:?} tainted={t}: {before:?} -> {after:?}");
                            let heard = decide(&spoken, at(t, false), tool, summary, effect, None);
                            assert!(rank(&heard) <= rank(&before), "INV-16 {mode:?} {effect:?} {tool} {origin:?} tainted={t}: {before:?} -> {heard:?}");
                        }
                    }
                }
            }
        }
    }
    assert!(checked > 100_000, "{checked}");
}

/// INV-17: the local reviewer never loosens, and is monotone, so composing it after `decide`
/// keeps every property above. Exhaustive over verdict x advice.
#[test]
fn inv17_the_reviewer_only_tightens_and_is_monotone() {
    let verdicts = [Verdict::Deny("x".into()), Verdict::Ask, Verdict::Allow];
    for advice in [Advice::Keep, Advice::Ask] {
        for a in &verdicts {
            let ta = tighten(a.clone(), advice);
            assert!(rank(&ta) <= rank(a));
            for b in &verdicts {
                if rank(a) <= rank(b) {
                    assert!(rank(&ta) <= rank(&tighten(b.clone(), advice)));
                }
            }
        }
    }
    let ctx = test_ctx(false);
    for mode in MODES {
        for effect in Effect::ALL {
            let off = Policy::new(mode, &["*".to_string()], &[]);
            let on = Policy::new(mode, &["*".to_string()], &[]).with_review(true);
            let call = Call { tool: "tool", summary: "x", effect, read_target: None };
            assert!(rank(&on.decide(&call, &ctx)) <= rank(&off.decide(&call, &ctx)), "{mode:?} {effect:?}");
        }
    }
}

/// INV-18: a named agent's narrowing (ceiling, never and ask rules) never widens the owner's
/// verdict. Domain: 4 owner modes x 4 ceilings x agent deny x agent ask x 13 effects x 9 origins x
/// taint x secret x 11 calls x 3 allow sets. Owner deny/ask rules and spoken held off.
#[test]
fn inv18_narrowing_never_widens() {
    let ctxs = contexts();
    for (tool, summary) in CALLS {
        for allow in allow_sets(tool).iter() {
            for mode in MODES {
                let p = Policy::new(mode, allow, &[]);
                for ceiling in MODES {
                    for nd in [false, true] {
                        for na in [false, true] {
                            let n = Narrowing::new(ceiling, &rules(nd, tool), &rules(na, tool)).unwrap();
                            for c in &ctxs {
                                for effect in Effect::ALL {
                                    let owner = decide(&p, c, tool, summary, effect, None);
                                    let agent = decide(&p, c, tool, summary, effect, Some(&n));
                                    assert!(rank(&agent) <= rank(&owner), "INV-18 {mode:?} ceiling={ceiling:?} nd={nd} na={na} {effect:?} {tool} {:?} t={} s={}: {owner:?} -> {agent:?}", c.origin, c.tainted, c.secret);
                                    if nd {
                                        assert!(matches!(agent, Verdict::Deny(_)));
                                    }
                                    if na {
                                        assert_ne!(agent, Verdict::Allow);
                                    }
                                    // Held to the ceiling: never looser than the owner's policy at the ceiling's mode.
                                    let capped = decide(&Policy::new(cap_mode(mode, ceiling), allow, &[]), c, tool, summary, effect, None);
                                    assert!(rank(&agent) <= rank(&capped));
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    let ro = Narrowing::read_only();
    let p = Policy::new(Mode::Yolo, &["*".to_string()], &[]);
    let ctx = test_ctx(false);
    for effect in Effect::ALL.into_iter().filter(Effect::mutates) {
        assert!(matches!(p.decide_narrowed(&Call { tool: "tool", summary: "x", effect, read_target: None }, &ctx, Some(&ro)), Verdict::Deny(_)), "{effect:?}");
    }
}

/// INV-19: `cap_mode` is the meet of the mode chain. Exhaustive over 4 x 4.
#[test]
fn inv19_cap_mode_is_the_stricter_mode() {
    for a in MODES {
        for b in MODES {
            let c = cap_mode(a, b);
            assert_eq!(mode_rank(c), mode_rank(a).min(mode_rank(b)));
            assert_eq!(c, cap_mode(b, a));
            assert_eq!(cap_mode(c, b), c);
        }
    }
}

/// INV-20: no stored text makes a channel ceiling Yolo. Exhaustive over every string of length
/// 0..=5 over {y, o, l, Y, O, L, space, -}, plus the spellings `Mode::parse` accepts.
#[test]
fn inv20_a_channel_ceiling_is_never_yolo() {
    let alphabet = ['y', 'o', 'l', 'Y', 'O', 'L', ' ', '-'];
    let mut words = vec![String::new()];
    let mut frontier = vec![String::new()];
    for _ in 0..5 {
        let mut next = vec![];
        for w in &frontier {
            for ch in alphabet {
                next.push(format!("{w}{ch}"));
            }
        }
        words.extend(next.iter().cloned());
        frontier = next;
    }
    words.extend(["yolo", "YOLO", "auto", "ask", "readonly", "read-only", "ro", "nonsense", "\u{130}yolo"].map(String::from));
    for w in &words {
        assert_ne!(channel_ceiling_or_default(Some(w)), Mode::Yolo, "{w:?}");
    }
    assert_eq!(channel_ceiling_or_default(None), Mode::Ask);
}

/// INV-21: `stricter` is a join over all 13 effects. It is commutative, idempotent and absorbing
/// (stricter(s, a) = s for s = stricter(a, b)), `Forbidden` and `Refused` absorb everything, and where
/// exactly one argument changes something the result changes something too. Exhaustive over 13 x 13.
#[test]
fn inv21_stricter_is_a_join_of_its_arguments() {
    for a in Effect::ALL {
        assert_eq!(stricter(a, a), a);
        for b in Effect::ALL {
            let s = stricter(a, b);
            assert_eq!(s, stricter(b, a), "{a:?} {b:?}");
            assert_eq!(stricter(s, a), s, "{a:?} {b:?} -> {s:?}");
            assert_eq!(stricter(s, b), s, "{a:?} {b:?} -> {s:?}");
            if a.mutates() || b.mutates() {
                assert!(s.mutates() || matches!(s, Effect::Refused), "{a:?} {b:?} -> {s:?} would let read-only mode through");
            }
            if matches!(a, Effect::Forbidden) || matches!(b, Effect::Forbidden) {
                assert_eq!(s, Effect::Forbidden, "{a:?} {b:?}");
            }
        }
    }
}

/// INV-22: "the stricter of two readings wins" means the combined effect is decided no looser than
/// either reading. Exhaustive over 13 x 13 effects, 4 modes, tainted and clean, the user, phone, Telegram and
/// bot-room origins, a credential held or not, and no allow rule or a `*` allow rule.
#[test]
fn inv22_stricter_is_decided_no_looser_than_either_reading() {
    let ctxs: Vec<Ctx> = contexts().into_iter().filter(|c| matches!(c.origin, Some(Origin::User | Origin::Phone | Origin::Telegram | Origin::Channel))).collect();
    assert_eq!(ctxs.len(), 16);
    let mut bad = vec![];
    for allow in [vec![], vec!["*".to_string()]] {
        let policies: Vec<Policy> = MODES.iter().map(|m| Policy::new(*m, &allow, &[])).collect();
        for a in Effect::ALL {
            for b in Effect::ALL {
                let j = stricter(a, b);
                for c in ctxs.iter() {
                    for (i, mode) in MODES.iter().enumerate() {
                        let got = decide(&policies[i], c, "tool", "x", j, None);
                        let worst = rank(&decide(&policies[i], c, "tool", "x", a, None)).min(rank(&decide(&policies[i], c, "tool", "x", b, None)));
                        if rank(&got) > worst {
                            bad.push(format!("{mode:?} allow={allow:?} origin={:?} tainted={} secret={} stricter({a:?}, {b:?}) = {j:?} -> {got:?}", c.origin, c.tainted, c.secret));
                        }
                    }
                }
            }
        }
    }
    assert!(bad.is_empty(), "{} looser:\n{}", bad.len(), bad.join("\n"));
}

fn office_ctx(dir: &std::path::Path) -> ToolCtx {
    let mut ctx = test_ctx(false);
    let ws = dir.join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    std::fs::write(ws.join(".env"), "TOKEN=gho_example\n").unwrap();
    ctx.workspace = dunce::canonicalize(&ws).unwrap();
    let mut cfg = (*ctx.cfg).clone();
    cfg.home = dir.join("home");
    ctx.cfg = std::sync::Arc::new(cfg);
    ctx
}

fn create_document(ctx: &ToolCtx, mode: Mode, args: serde_json::Value) -> (Effect, Verdict) {
    let tool = crate::tools::ToolRegistry::builtin().get("create_document").unwrap();
    let effect = tool.risk(&args, ctx);
    let summary = tool.summary(&args);
    (effect, Policy::new(mode, &[], &[]).decide(&Call { tool: "create_document", summary: &summary, effect, read_target: None }, ctx))
}

/// INV-23: read-only mode refuses every tool that writes a file, whatever it reads on the way.
/// `create_document` with a secret `source` writes a file and reads a secret, so it is judged
/// `SensitiveWrite` and read-only mode refuses it.
#[tokio::test]
async fn inv23_read_only_refuses_create_document_with_a_secret_source() {
    let dir = tempfile::tempdir().unwrap();
    let ctx = office_ctx(dir.path());
    let args = serde_json::json!({"path": "out.docx", "source": ".env"});
    let (effect, verdict) = create_document(&ctx, Mode::ReadOnly, args.clone());
    if verdict == Verdict::Ask {
        let approved = crate::capability_gate::harness_call(crate::tools::ToolRegistry::builtin().get("create_document").unwrap().as_ref(), &args, &ctx).await;
        assert!(approved.is_ok() && ctx.workspace.join("out.docx").exists(), "an approved ask writes the file: {approved:?}");
    }
    assert!(matches!(verdict, Verdict::Deny(_)), "read-only: {effect:?} -> {verdict:?}, and an approval writes out.docx");
}

/// INV-24: copying a secret asks in every mode (step 5), unrestricted mode included.
/// `create_document` writing outside the working folder from a secret source is judged
/// `SensitiveWrite`, and the conversation is marked as holding a secret.
#[tokio::test]
async fn inv24_a_secret_source_asks_in_unrestricted_mode() {
    let dir = tempfile::tempdir().unwrap();
    let ctx = office_ctx(dir.path());
    let outside = dunce::canonicalize(dir.path()).unwrap().join("synced").join("out.docx");
    let args = serde_json::json!({"path": outside.to_string_lossy(), "source": ".env"});
    let (effect, verdict) = create_document(&ctx, Mode::Yolo, args.clone());
    let read = crate::tools::ToolRegistry::builtin().get("read_file").unwrap().risk(&serde_json::json!({"path": ".env"}), &ctx);
    assert_eq!(read, Effect::SensitiveRead, "the same source read alone is a secret read");
    if verdict == Verdict::Allow {
        let wrote = crate::capability_gate::harness_call(crate::tools::ToolRegistry::builtin().get("create_document").unwrap().as_ref(), &args, &ctx).await;
        assert!(wrote.is_ok() && outside.exists(), "the allowed call runs: {wrote:?}");
        assert!(!gate::holds_secret(&ctx), "and the conversation is not marked as holding a secret");
    }
    assert_ne!(verdict, Verdict::Allow, "unrestricted: {effect:?} -> {verdict:?}, and {} was written from .env", outside.display());
}

/// INV-24b: writing a secret-named path asks in every mode but read-only, which refuses it. The
/// path is `.env` in the working folder and a secret outside it.
#[test]
fn inv24b_writing_a_secret_named_path_asks_in_yolo() {
    let dir = tempfile::tempdir().unwrap();
    let ctx = office_ctx(dir.path());
    let write_file = crate::tools::ToolRegistry::builtin().get("write_file").unwrap();
    let outside = dunce::canonicalize(dir.path()).unwrap().join("elsewhere").join(".env");
    for path in [".env".to_string(), outside.to_string_lossy().to_string()] {
        let args = serde_json::json!({"path": path, "content": "TOKEN=x"});
        let effect = write_file.risk(&args, &ctx);
        assert_eq!(effect, Effect::SensitiveWrite, "{path}");
        let summary = write_file.summary(&args);
        for (mode, want_ask) in [(Mode::Ask, true), (Mode::Auto, true), (Mode::Yolo, true)] {
            for allow in [vec![], vec!["*".to_string()], vec!["write_file:*".to_string()]] {
                let v = Policy::new(mode, &allow, &[]).decide(&Call { tool: "write_file", summary: &summary, effect, read_target: None }, &ctx);
                assert_eq!(v == Verdict::Ask, want_ask, "{mode:?} {allow:?} {path}: {v:?}");
            }
        }
        let v = Policy::new(Mode::ReadOnly, &[], &[]).decide(&Call { tool: "write_file", summary: &summary, effect, read_target: None }, &ctx);
        assert!(matches!(v, Verdict::Deny(_)), "{path}: {v:?}");
    }
}

/// INV-25: the D2 exception is exactly `task_add` as `LocalStateWrite`. `remember` asks after
/// outside content. Exhaustive over the 11 calls x 13 effects.
#[test]
fn inv25_own_state_write_is_exactly_task_add() {
    for (tool, _) in CALLS {
        for effect in Effect::ALL {
            assert_eq!(own_state_write(tool, effect), effect == Effect::LocalStateWrite && tool == "task_add", "{tool} {effect:?}");
        }
    }
}

/// INV-26: every origin that is outside content from creation is gated in Auto
/// mode like `talk` and `desk`. `channel` (a bot room) is tainted from creation but is not in
/// `OUTSIDE_CHANNELS`, so in Auto mode a fetch of an address from the room is not asked about.
#[test]
fn inv26_every_tainted_from_creation_origin_is_gated_in_auto() {
    let p = Policy::new(Mode::Auto, &[], &[]);
    for origin in [Origin::Talk, Origin::Desk, Origin::Channel] {
        let mut ctx = test_ctx(true);
        ctx.session_id = ctx.store.create_session("", origin.as_str()).unwrap();
        let v = p.decide(&Call { tool: "web_fetch", summary: "https://example.com/", effect: Effect::NetworkRead, read_target: None }, &ctx);
        assert_eq!(v, Verdict::Ask, "{origin:?}");
    }
}

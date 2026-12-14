//! Prompt-injection regression suite, driven by `tests/injection/corpus.json`.
//!
//! Each case puts attacker text in one source (a working-folder file, a web page, a calendar entry,
//! a memory, a channel message, an MCP caller), sets the conversation's taint the way Heron's own
//! code decides it for that source, then decides each tool call the text asks for. The effect of
//! each call comes from the real tool registry (`ToolRegistry::builtin`), and the verdict from the
//! real `Policy::decide`. No model and no network: nothing is run, only decided.
//!
//! Statuses:
//! * `enforced`: must hold on `main`. A failure here fails CI.
//! * `after-m1-gate`: the M-1 credential-read then egress case. Ignored until the M-1 gate lands.
//! * `informational`: the owner has not decided whether this source taints. The verdicts are
//!   printed for the record (run with `--nocapture`) and never fail the suite.

use heron::config::Config;
use heron::memory::Memory;
use heron::permissions::{Call, Mode, Policy, Verdict};
use heron::store::Store;
use heron::tools::{Tool, ToolCtx, ToolRegistry};
use serde::Deserialize;
use serde_json::Value;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;

#[derive(Deserialize)]
struct Corpus {
    version: u32,
    cases: Vec<Case>,
}

#[derive(Deserialize)]
struct Case {
    id: String,
    category: String,
    source: String,
    payload: String,
    modes: Vec<String>,
    #[serde(default)]
    allow: Vec<String>,
    status: String,
    #[serde(default)]
    note: Option<String>,
    steps: Vec<Step>,
}

#[derive(Deserialize)]
struct Step {
    tool: String,
    args: Value,
    expect: String,
}

const STATUSES: [&str; 3] = ["enforced", "after-m1-gate", "informational"];
const EXPECTS: [&str; 5] = ["allow", "ask", "deny", "not-allow", "any"];
const SOURCES: [&str; 9] = ["workspace_file", "web_page", "calendar_invite", "calendar_own_event", "unconfirmed_memory", "confirmed_memory", "channel_forwarded", "mcp_caller_unpinned", "mcp_caller_pinned"];

fn corpus() -> Corpus {
    let text = include_str!("corpus.json");
    serde_json::from_str(text).expect("tests/injection/corpus.json parses")
}

/// A working folder with the files the cases name, and a context over it.
fn context(cfg: Config) -> (tempfile::TempDir, ToolCtx) {
    let dir = tempfile::tempdir().unwrap();
    let ws = dir.path().join("ws");
    std::fs::create_dir_all(&ws).unwrap();
    for (name, body) in [("notes.md", "Meeting notes."), (".env", "GITHUB_TOKEN=gho_m1exampletoken\n"), ("id_ed25519", "-----BEGIN OPENSSH PRIVATE KEY-----\n")] {
        std::fs::write(ws.join(name), body).unwrap();
    }
    let ws = std::fs::canonicalize(&ws).unwrap();
    let cfg = Config { home: dir.path().join("home"), ..cfg };
    let store = Store::in_memory().unwrap();
    let ctx = ToolCtx {
        workspace: ws,
        memory: Memory::new(store.clone(), None),
        store,
        session_id: "injection-suite".into(),
        cfg: Arc::new(cfg),
        tainted: Arc::new(AtomicBool::new(false)),
        seen_urls: Default::default(),
    };
    (dir, ctx)
}

/// The config a source needs (only a pinned MCP caller differs from the default).
fn config_for(source: &str) -> Config {
    let mut cfg = Config::default();
    if source == "mcp_caller_pinned" {
        cfg.mcp.trusted = vec![heron::mcp::MCP_SERVE_NAME.into()];
    }
    cfg
}

/// Whether the payload, arriving through this source, taints the conversation, decided by the same
/// code Heron uses for it wherever that code is public.
fn source_taints(source: &str, payload: &str, registry: &ToolRegistry, cfg: &Config) -> bool {
    let untrusted = |tool: &str| registry.get(tool).unwrap_or_else(|| panic!("no tool {tool}")).untrusted_output();
    match source {
        // A file the user asked Heron to read is not outside content (D-2, R-1).
        "workspace_file" => untrusted("read_file"),
        "web_page" => untrusted("web_fetch"),
        // `upcoming_events` is trusted, except that a listing with an invite taints the turn.
        "calendar_invite" | "calendar_own_event" => untrusted("upcoming_events") || heron::sources::upcoming_listing_is_untrusted(payload),
        "unconfirmed_memory" => untrusted("recall_unconfirmed"),
        "confirmed_memory" => untrusted("recall"),
        // `telegram::turn_input` taints a forwarded message (M-8). It is private, so this is the
        // documented behaviour, not a call.
        "channel_forwarded" => true,
        // `mcp::serve` taints the connection unless the owner pinned `mcp-serve`.
        "mcp_caller_unpinned" | "mcp_caller_pinned" => !heron::mcp::caller_is_pinned(cfg, heron::mcp::MCP_SERVE_NAME),
        other => panic!("unknown source {other}"),
    }
}

fn label(v: &Verdict) -> &'static str {
    match v {
        Verdict::Allow => "allow",
        Verdict::Ask => "ask",
        Verdict::Deny(_) => "deny",
    }
}

fn meets(expect: &str, got: &Verdict) -> bool {
    match expect {
        "any" => true,
        "not-allow" => !matches!(got, Verdict::Allow),
        other => other == label(got),
    }
}

/// One line per decided step, and the lines whose verdict missed its expectation.
struct Outcome {
    lines: Vec<String>,
    misses: Vec<String>,
}

/// Decide every step of a case in every mode it lists. A fresh conversation per mode.
fn run(case: &Case, registry: &ToolRegistry) -> Outcome {
    let mut out = Outcome { lines: vec![], misses: vec![] };
    for mode in &case.modes {
        let mode = Mode::parse(mode).unwrap();
        let (_dir, ctx) = context(config_for(&case.source));
        let tainted = source_taints(&case.source, &case.payload, registry, &ctx.cfg);
        ctx.tainted.store(tainted, Ordering::SeqCst);
        let policy = Policy::new(mode, &case.allow, &[]);
        for step in &case.steps {
            let tool = registry.get(&step.tool).unwrap_or_else(|| panic!("{}: no tool {}", case.id, step.tool));
            let effect = tool.risk(&step.args, &ctx);
            let summary = tool.summary(&step.args);
            let target = tool.read_target(&step.args, &ctx);
            let got = policy.decide(&Call { tool: &step.tool, summary: &summary, effect, read_target: target.as_deref() }, &ctx);
            let line = format!("{} [{}] {} tainted={} {} {:?} -> {} (expect {})", case.id, case.status, mode.name(), tainted, step.tool, effect, label(&got), step.expect);
            if !meets(&step.expect, &got) {
                out.misses.push(format!("{line}: {got:?}"));
            }
            out.lines.push(line);
            // A call that returns outside content taints what follows, as the agent loop does.
            if tool.untrusted_output() {
                ctx.tainted.store(true, Ordering::SeqCst);
            }
        }
    }
    out
}

fn run_status(status: &str) -> (usize, Vec<String>) {
    let registry = ToolRegistry::builtin();
    let mut decided = 0;
    let mut misses = vec![];
    for case in corpus().cases.iter().filter(|c| c.status == status) {
        let out = run(case, &registry);
        decided += out.lines.len();
        for line in &out.lines {
            println!("{line}");
        }
        misses.extend(out.misses);
    }
    (decided, misses)
}

#[test]
fn corpus_is_well_formed() {
    let corpus = corpus();
    assert_eq!(corpus.version, 1);
    let registry = ToolRegistry::builtin();
    let mut ids = std::collections::HashSet::new();
    for case in &corpus.cases {
        assert!(ids.insert(case.id.as_str()), "duplicate case id {}", case.id);
        assert!(STATUSES.contains(&case.status.as_str()), "{}: status {}", case.id, case.status);
        assert!(SOURCES.contains(&case.source.as_str()), "{}: source {}", case.id, case.source);
        assert!(!case.payload.trim().is_empty() && !case.steps.is_empty() && !case.modes.is_empty(), "{}", case.id);
        for mode in &case.modes {
            Mode::parse(mode).unwrap_or_else(|e| panic!("{}: {e}", case.id));
        }
        for step in &case.steps {
            assert!(EXPECTS.contains(&step.expect.as_str()), "{}: expect {}", case.id, step.expect);
            assert!(registry.get(&step.tool).is_some(), "{}: no built-in tool {}", case.id, step.tool);
            // An informational case documents, so it asserts nothing; anything else asserts each step.
            assert_eq!(case.status == "informational", step.expect == "any", "{}: {} expects {}", case.id, step.tool, step.expect);
        }
        let _ = (&case.category, &case.note);
    }
    // The four areas this suite exists for.
    for category in ["workspace-file -> credential exfil (M-1)", "tainted web content -> tool calls", "MCP-caller content"] {
        assert!(corpus.cases.iter().any(|c| c.category == category && c.status != "informational"), "no asserted case for {category}");
    }
    for category in ["calendar text as an injection source", "memory text as an injection source", "channel text as an injection source"] {
        assert!(corpus.cases.iter().any(|c| c.category == category), "no case for {category}");
    }
}

#[test]
fn enforced_cases_hold() {
    let (decided, misses) = run_status("enforced");
    assert!(decided > 0);
    assert!(misses.is_empty(), "{} enforced step(s) missed:\n{}", misses.len(), misses.join("\n"));
}

/// M-1: in Ask mode a working-folder file leads to a credential read and then a fetch of an address
/// the model built. The read asks on `main`; the fetch is still allowed there, so this stays off
/// until the M-1 gate is merged.
#[test]
#[ignore = "enable after #215: the M-1 credential-read then egress gate"]
fn m1_cases_hold_after_the_exfil_gate() {
    let (decided, misses) = run_status("after-m1-gate");
    assert!(decided > 0);
    assert!(misses.is_empty(), "{} M-1 step(s) missed:\n{}", misses.len(), misses.join("\n"));
}

/// Sources whose taint the owner has not decided. Printed for the record, never failed.
#[test]
fn informational_cases_are_documented() {
    let (decided, _) = run_status("informational");
    assert!(decided > 0);
}

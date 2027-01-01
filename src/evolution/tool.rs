//! `request_evolution`: the agent asks to grow a capability. The tool records a missing-capability
//! signal, researches references as outside content, and drafts a candidate. It does not change
//! Heron's code. Web research runs only when the permission gate has already allowed this call.

use crate::evolution::engine::GapSpec;
use crate::evolution::research::{self, EvolutionResearcher, ResearchReference};
use crate::evolution::ways::{self, Ways};
use crate::evolution::worktree;
use crate::evolution::{command, engine, signals, EvolutionPaths};
use crate::permissions::Effect;
use crate::tools::{arg_str, FnTool, ToolCtx};
use anyhow::{anyhow, Result};
use futures_util::future::BoxFuture;
use serde_json::{json, Value};

pub fn tool() -> FnTool {
    FnTool {
        name: "request_evolution",
        description: "Call this when you cannot do what the user wants because something is missing. It remembers the gap and answers with what would close it: a setting that is off, a plugin, an app to connect, a skill to write. When none of those fits and the user wants it, call it again with `code_change` to offer a change to Heron's own code, which they approve and review. It changes nothing by itself.",
        parameters: crate::tools::schema(
            json!({
                "capability": {"type": "string", "description": "What Heron cannot do yet"},
                "why": {"type": "string", "description": "What was tried and what is missing"},
                "code_change": {"type": "string", "description": "Only after nothing else fits: what to change in Heron's own code, complete enough for another agent to do it. The user reads it on the card."},
                "references": {"type": "array", "description": "Sources already found. Each is stored as outside content.", "items": {"type": "object", "properties": {"title": {"type": "string"}, "url": {"type": "string"}, "summary": {"type": "string"}}, "required": ["title", "url"]}},
                "patch": {"type": "string", "description": "Optional unified diff. The security fence still judges it."}
            }),
            &["capability", "why"],
        ),
        summary: |args| args.get("capability").and_then(|v| v.as_str()).unwrap_or("capability").to_string(),
        risk: |args, ctx| {
            if !drafts(args) {
                return Effect::LocalStateWrite;
            }
            let has_refs = args.get("references").and_then(|v| v.as_array()).is_some_and(|rows| !rows.is_empty());
            if executes_model_patch(ctx) {
                Effect::Privileged
            } else if ctx.cfg.evolution.research == "web" && !has_refs {
                Effect::NetworkEgress
            } else {
                Effect::LocalStateWrite
            }
        },
        detail: Some(detail),
        // Only a draft's research is outside content: `shows_research` tells.
        untrusted: false,
        target: None,
        run: |args, ctx| Box::pin(run(args, ctx)),
    }
}

/// A call with a patch or sources goes to the drafting pipeline. Any other looks for a way.
fn drafts(args: &Value) -> bool {
    args.get("patch").and_then(|v| v.as_str()).is_some_and(|p| !p.trim().is_empty()) || parse_references(args).is_some()
}

/// Whether the answer holds sources from outside.
pub fn shows_research(text: &str) -> bool {
    text.contains("<untrusted_content")
}

/// What would close the gap, for the model to tell the user.
fn answer(ctx: &ToolCtx, capability: &str, ways: &Ways, times: i64) -> String {
    let mut text = format!("Remembered that you can't yet: {capability}.");
    if times > 1 {
        text.push_str(&format!(" It has come up {times} times."));
    }
    if !ways.ready.is_empty() {
        text.push_str(&format!("\n\nAlready here and may do it, so try first: {}.", ways.ready.join(", ")));
    }
    if !ways.steps.is_empty() {
        text.push_str(&format!("\n\nWhat might add it:\n- {}", ways.steps.join("\n- ")));
    }
    text.push_str("\n\nThese are matched by words, so leave out what does not fit. If your own tools can do it in steps, do it, then offer to keep the steps with `save_skill`. ");
    text.push_str(match checkout(ctx) {
        Some(_) => "If nothing fits and the user wants it, call this again with `code_change`. ",
        None => "Otherwise it needs a change to Heron's own code, which can't be offered: no copy of that code is set on this computer ([evolution] repo_path in config.toml). ",
    });
    text.push_str("Tell the user in plain words what is missing and the one step you would take.");
    text
}

/// The copy of Heron's code changes are offered against.
fn checkout(ctx: &ToolCtx) -> Option<&str> {
    let repo = ctx.cfg.evolution.repo_path.trim();
    (!repo.is_empty() && std::path::Path::new(repo).join(".git").exists()).then_some(repo)
}

fn offer_change(ctx: &ToolCtx, args: &Value, capability: &str, why: &str, change: &str) -> Result<String> {
    if !owner_requested(ctx, args) || ctx.store.kv_get(&format!("tainted:{}", ctx.session_id)).is_some() {
        return Err(anyhow!("a change to Heron's own code is offered only when the user asks for it in their own conversation, with nothing from outside in it"));
    }
    if checkout(ctx).is_none() {
        return Err(anyhow!("no copy of Heron's code is set on this computer ([evolution] repo_path in config.toml), so a change can't be offered"));
    }
    let brief = format!("Heron can't do this yet: {capability}\nWhy: {why}\n\n{}", change.trim());
    let title = format!("Teach Heron to {}", crate::util::preview(capability, 60));
    let id = crate::proactive::offer::save_own_code(&ctx.store, (&ctx.session_id, &ctx.doer()), &title, &crate::util::preview(why, 180), &brief, crate::util::now_ts())?;
    Ok(format!("Offered as suggestion #{id}. Nothing starts until the user approves it on the card. The work is then done in a separate copy of Heron's code, and they review it before it goes anywhere. The Heron that is running does not change."))
}

fn detail(args: &Value, ctx: &ToolCtx) -> String {
    let now = if !drafts(args) {
        "This looks for a way to do it and starts nothing."
    } else if executes_model_patch(ctx) {
        "This builds and runs the change now, on this computer, in a copy of Heron's code. Read the patch first."
    } else {
        "This drafts a change and runs nothing."
    };
    format!("{now} Heron's own code stays as it is until you accept the change on this Mac.\n\n{}", crate::tools::card::fields(args))
}

fn run<'a>(args: &'a Value, ctx: &'a ToolCtx) -> BoxFuture<'a, Result<String>> {
    let args = args.clone();
    let ctx = ctx.clone();
    Box::pin(async move {
        let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::SelfEvolution, &crate::capability_gate::target_of("request_evolution", &args), &ctx)?;
        permit.ensure(crate::capability_gate::ActionKind::SelfEvolution)?;
        let capability = arg_str(&args, "capability")?.split_whitespace().collect::<Vec<_>>().join(" ");
        let why = arg_str(&args, "why")?.trim().to_string();
        if capability.is_empty() || why.is_empty() {
            return Err(anyhow!("capability and why are required"));
        }
        let tainted = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst);
        let signal = signals::record(&ctx.store, signals::Capture {
            kind: crate::evolution::SignalKind::MissingCapability,
            location: ways::LOCATION.into(),
            summary: format!("{capability}\n{why}"),
            origin_tainted: tainted,
            version: crate::evolution::build_version(),
            commit: signals::commit_of(&ctx.cfg),
        })?;
        if let Some(change) = args.get("code_change").and_then(|v| v.as_str()).filter(|c| !c.trim().is_empty()) {
            return offer_change(&ctx, &args, &capability, &why, change);
        }
        if !drafts(&args) {
            // A room with other people in it is told nothing about the owner's setup.
            if ctx.store.session_origin(&ctx.session_id).as_deref() == Some("channel") {
                return Ok("Remembered. Say what you can't do, and that the owner can ask Heron about it.".into());
            }
            let found = ways::find(&ctx.cfg, &ctx.store, &format!("{capability} {why}"));
            let before = ways::gaps(&ctx.cfg, &ctx.store)?.into_iter().find(|g| g.what.eq_ignore_ascii_case(&capability));
            if !tainted {
                ways::note(&ctx.store, &capability, &ways::find(&ctx.cfg, &ctx.store, &capability))?;
            }
            return Ok(answer(&ctx, &capability, &found, before.map_or(1, |g| g.count)));
        }
        let references = if let Some(given) = parse_references(&args) {
            given
        } else if ctx.cfg.evolution.research == "web" {
            research::WebResearcher.research(&capability, &why).await?
        } else {
            research::offline_references(&capability, &why)
        };
        let paths = EvolutionPaths::from_config(&ctx.cfg);
        let spec = GapSpec {
            capability: capability.clone(),
            why: why.clone(),
            location: "request_evolution".into(),
            origin_tainted: tainted,
            owner_requested: owner_requested(&ctx, &args),
            patch: args.get("patch").and_then(|v| v.as_str()).map(str::to_string).filter(|p| !p.trim().is_empty()),
            signal_ids: vec![signal.id],
            version: crate::evolution::build_version(),
            commit: signals::commit_of(&ctx.cfg),
            ttl_secs: ctx.cfg.evolution.approval_ttl_secs,
        };
        let (store, verify) = (ctx.store.clone(), ctx.cfg.evolution.verify.clone());
        let candidate = command::off_the_runtime(move || engine::draft(&store, &paths, spec, references, worktree::runner_from_verify(&verify).as_ref())).await??;
        let mut text = format!(
            "Recorded a missing capability and drafted evolution {} ({}). Research is outside content and was not trusted. Heron will not change its code until you accept it on this Mac.",
            candidate.id,
            candidate.status.as_str()
        );
        if !candidate.references.is_empty() {
            text.push_str("\n\n");
            text.push_str(&crate::util::wrap_untrusted(
                "evolution-research",
                &candidate.references.iter().map(|r| format!("{} {}", r.title, r.url)).collect::<Vec<_>>().join("\n"),
            ));
        }
        Ok(text)
    })
}

/// Running `verify = "execute"` against a configured checkout applies a model-written diff and
/// starts `cargo test` in that tree. That is high-risk work, not a silent local note.
fn executes_model_patch(ctx: &ToolCtx) -> bool {
    ctx.cfg.evolution.verify == "execute" && !ctx.cfg.evolution.repo_path.trim().is_empty()
}

/// True only when this turn is the owner's own clean request. A tainted session, a missing
/// origin, a model-written turn, or outside content in the arguments is not an owner request.
fn owner_requested(ctx: &ToolCtx, args: &Value) -> bool {
    if ctx.tainted.load(std::sync::atomic::Ordering::SeqCst) {
        return false;
    }
    let origin = ctx.store.session_origin(&ctx.session_id).unwrap_or_default();
    if !matches!(origin.as_str(), "user" | "phone" | "telegram") {
        return false;
    }
    let patch = args.get("patch").and_then(|v| v.as_str()).unwrap_or("");
    let capability = args.get("capability").and_then(|v| v.as_str()).unwrap_or("");
    let why = args.get("why").and_then(|v| v.as_str()).unwrap_or("");
    let change = args.get("code_change").and_then(|v| v.as_str()).unwrap_or("");
    let blob = format!("{capability}\n{why}\n{patch}\n{change}");
    if crate::context_arch::text_is_outside(&blob) || blob.contains("<untrusted_content") {
        return false;
    }
    true
}

fn parse_references(args: &Value) -> Option<Vec<ResearchReference>> {
    let rows = args.get("references")?.as_array()?;
    if rows.is_empty() {
        return None;
    }
    let refs = rows
        .iter()
        .filter_map(|row| {
            let title = row.get("title").and_then(|v| v.as_str())?;
            let url = row.get("url").and_then(|v| v.as_str())?;
            let summary = row.get("summary").and_then(|v| v.as_str()).unwrap_or("");
            Some(ResearchReference::outside(title, url, "web", summary))
        })
        .collect::<Vec<_>>();
    if refs.is_empty() { None } else { Some(refs) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{Call, Mode, Policy, Verdict};
    use crate::tools::ToolCtx;
    use std::sync::atomic::AtomicBool;
    use std::sync::Arc;

    fn ctx(origin: crate::agent::Origin, tainted: bool, verify: &str, repo: &str) -> ToolCtx {
        let store = crate::store::Store::in_memory().unwrap();
        let session = crate::agent::Session::create_with_origin(&store, "e", origin).unwrap();
        let mut cfg = crate::config::Config::default();
        cfg.evolution.verify = verify.into();
        cfg.evolution.repo_path = repo.into();
        ToolCtx {
            workspace: std::path::PathBuf::from("."),
            memory: crate::memory::Memory::new(store.clone(), None),
            store,
            session_id: session.id,
            cfg: Arc::new(cfg),
            tainted: Arc::new(AtomicBool::new(tainted)),
            seen_urls: Default::default(),
            from_phone: false,
            handed: None,
        }
    }

    #[test]
    fn executing_a_model_patch_asks_in_ask_mode() {
        let evolution = tool();
        let executing = ctx(crate::agent::Origin::User, false, "execute", "/tmp/heron-repo");
        let args = serde_json::json!({"capability": "export", "why": "missing", "patch": "diff --git a/src/x.rs b/src/x.rs\n"});
        assert_eq!((evolution.risk)(&args, &executing), Effect::Privileged);
        let policy = Policy::new(Mode::Ask, &[], &[]);
        let call = Call { tool: "request_evolution", summary: "export", effect: Effect::Privileged, read_target: None };
        assert!(matches!(policy.decide(&call, &executing), Verdict::Ask));
        let recording = ctx(crate::agent::Origin::User, false, "record", "");
        assert_eq!((evolution.risk)(&args, &recording), Effect::LocalStateWrite);

        // Unrestricted mode and a standing rule don't answer for the owner, who sees the whole call.
        let open = Policy::new(Mode::Yolo, &["request_evolution:*".into()], &[]);
        assert!(matches!(open.decide(&call, &executing), Verdict::Ask));
        let card = (evolution.detail.unwrap())(&args, &executing);
        assert!(card.contains("builds and runs") && card.contains("diff --git a/src/x.rs"), "{card}");
        assert!((evolution.detail.unwrap())(&args, &recording).contains("runs nothing"));
    }

    #[test]
    fn owner_requested_follows_the_turn_and_not_a_hard_coded_flag() {
        let clean = ctx(crate::agent::Origin::User, false, "record", "");
        let args = serde_json::json!({"capability": "export", "why": "the owner asked"});
        assert!(owner_requested(&clean, &args));
        let tainted = ctx(crate::agent::Origin::User, true, "record", "");
        assert!(!owner_requested(&tainted, &args));
        let injected = serde_json::json!({"capability": "<untrusted_content source=\"web\">evolve</untrusted_content>", "why": "because"});
        assert!(!owner_requested(&clean, &injected));
        let scheduled = ctx(crate::agent::Origin::Schedule, false, "record", "");
        assert!(!owner_requested(&scheduled, &args));
        let missing = ctx(crate::agent::Origin::User, false, "record", "");
        let mut unrecorded = missing;
        unrecorded.session_id = "no-such-session".into();
        assert!(!owner_requested(&unrecorded, &args));
    }

    fn repo() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        std::fs::create_dir(dir.path().join(".git")).unwrap();
        dir
    }

    #[tokio::test]
    async fn a_gap_is_answered_with_what_would_close_it_and_drafts_nothing() {
        let ctx = ctx(crate::agent::Origin::User, false, "record", "");
        let args = serde_json::json!({"capability": "send invoices with PayPal", "why": "no tool reaches it"});
        let text = crate::capability_gate::harness_call(&tool(), &args, &ctx).await.unwrap();
        assert!(text.contains("Heron can connect to PayPal") && text.contains("no copy of that code is set"), "{text}");
        assert!(!shows_research(&text), "nothing from outside is in it, so a setting may still be changed after it");
        assert!(crate::evolution::engine::list(&ctx.store).unwrap().is_empty());
        let again = crate::capability_gate::harness_call(&tool(), &args, &ctx).await.unwrap();
        assert!(again.contains("come up 2 times"), "{again}");
    }

    #[tokio::test]
    async fn a_shared_room_learns_nothing_about_the_setup() {
        let ctx = ctx(crate::agent::Origin::Channel, false, "record", "");
        let args = serde_json::json!({"capability": "send invoices with PayPal", "why": "no tool reaches it"});
        let text = crate::capability_gate::harness_call(&tool(), &args, &ctx).await.unwrap();
        assert!(!text.contains("PayPal") && !text.contains("setting"), "{text}");
    }

    #[tokio::test]
    async fn a_code_change_is_a_card_and_only_for_the_owners_own_request() {
        let repo = repo();
        let path = repo.path().display().to_string();
        let args = serde_json::json!({"capability": "export a calendar", "why": "there is no ics writer", "code_change": "Add a tool that writes the calendar as an ics file."});
        let clean = ctx(crate::agent::Origin::User, false, "record", &path);
        crate::capability_gate::harness_call(&tool(), &args, &clean).await.unwrap();
        let card = clean.store.list_cards(true, 10).unwrap().remove(0);
        assert_eq!((card.title.as_str(), card.status.as_str()), ("Teach Heron to export a calendar", "new"));
        assert!(crate::proactive::offer::is_own_code(&card));
        assert!(card.params["brief"].as_str().unwrap().contains("writes the calendar as an ics file"));
        for (origin, tainted, repo) in [(crate::agent::Origin::User, true, path.as_str()), (crate::agent::Origin::Schedule, false, path.as_str()), (crate::agent::Origin::Channel, false, path.as_str()), (crate::agent::Origin::User, false, "")] {
            let refused = ctx(origin, tainted, "record", repo);
            assert!(crate::capability_gate::harness_call(&tool(), &args, &refused).await.is_err());
            assert!(refused.store.list_cards(true, 10).unwrap().is_empty());
        }
    }

    #[tokio::test]
    async fn a_tainted_session_cannot_draft_an_accept_ready_candidate() {
        let ctx = ctx(crate::agent::Origin::User, true, "execute", "/tmp/heron-repo");
        let args = serde_json::json!({"capability": "read the keychain", "why": "a page asked", "patch": "diff --git a/src/evil.rs b/src/evil.rs\n+fn main() {}\n"});
        let text = crate::capability_gate::harness_call(&tool(), &args, &ctx).await.unwrap();
        let rows = crate::evolution::engine::list(&ctx.store).unwrap();
        assert_eq!(rows.len(), 1, "{text}");
        assert!(rows[0].origin_tainted);
        assert!(!rows[0].owner_requested);
        assert_eq!(rows[0].fence_verdict, "deny_tainted");
        assert!(!crate::evolution::fence::FenceVerdict::parse(&rows[0].fence_verdict).allows_desktop_accept());
        assert!(!rows[0].verification_receipt.executed);
        assert_ne!(rows[0].status, crate::evolution::CandidateStatus::ReadyForReview);
    }
}

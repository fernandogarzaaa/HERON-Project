//! `request_evolution`: the agent asks to grow a capability. The tool records a missing-capability
//! signal, researches references as outside content, and drafts a candidate. It does not change
//! Heron's code. Web research runs only when the permission gate has already allowed this call.

use crate::evolution::engine::GapSpec;
use crate::evolution::research::{self, EvolutionResearcher, ResearchReference};
use crate::evolution::worktree;
use crate::evolution::{engine, signals, EvolutionPaths};
use crate::permissions::Effect;
use crate::tools::{arg_str, FnTool, ToolCtx};
use anyhow::{anyhow, Result};
use futures_util::future::BoxFuture;
use serde_json::{json, Value};

pub fn tool() -> FnTool {
    FnTool {
        name: "request_evolution",
        description: "Ask to grow a capability Heron does not have. Records the gap, researches references as outside content, and drafts an evolution the owner accepts on this Mac. Does not edit Heron's code or loosen its rules.",
        parameters: crate::tools::schema(
            json!({
                "capability": {"type": "string", "description": "What Heron cannot do yet"},
                "why": {"type": "string", "description": "What was tried and what is missing"},
                "references": {"type": "array", "description": "Sources already found. Each is stored as outside content.", "items": {"type": "object", "properties": {"title": {"type": "string"}, "url": {"type": "string"}, "summary": {"type": "string"}}, "required": ["title", "url"]}},
                "patch": {"type": "string", "description": "Optional unified diff. The security fence still judges it."}
            }),
            &["capability", "why"],
        ),
        summary: |args| args.get("capability").and_then(|v| v.as_str()).unwrap_or("capability").to_string(),
        risk: |args, ctx| {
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
        untrusted: true,
        target: None,
        run: |args, ctx| Box::pin(run(args, ctx)),
    }
}

fn detail(args: &Value, ctx: &ToolCtx) -> String {
    let now = if executes_model_patch(ctx) {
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
        let capability = arg_str(&args, "capability")?.trim().to_string();
        let why = arg_str(&args, "why")?.trim().to_string();
        if capability.is_empty() || why.is_empty() {
            return Err(anyhow!("capability and why are required"));
        }
        let tainted = ctx.tainted.load(std::sync::atomic::Ordering::SeqCst);
        let signal = signals::record(&ctx.store, signals::Capture {
            kind: crate::evolution::SignalKind::MissingCapability,
            location: "request_evolution".into(),
            summary: format!("{capability}: {why}"),
            origin_tainted: tainted,
            version: crate::evolution::build_version(),
            commit: signals::commit_of(&ctx.cfg),
        })?;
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
        let runner = worktree::runner_from_verify(&ctx.cfg.evolution.verify);
        let candidate = engine::draft(&ctx.store, &paths, spec, references, runner.as_ref())?;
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
    let blob = format!("{capability}\n{why}\n{patch}");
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

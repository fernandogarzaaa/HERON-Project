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
            if ctx.cfg.evolution.research == "web" && !has_refs { Effect::NetworkEgress } else { Effect::LocalStateWrite }
        },
        detail: Some(|args, _| format!("Draft an evolution for \"{}\". Heron will not change its code until you accept it on this Mac.", args.get("capability").and_then(|v| v.as_str()).unwrap_or(""))),
        untrusted: true,
        target: None,
        run: |args, ctx| Box::pin(run(args, ctx)),
    }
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
            owner_requested: true,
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

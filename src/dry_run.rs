//! A dry run of an automation: what each step would do, with nothing done.
//!
//! The steps are walked the way [`crate::workflow::run`] walks them, but no tool is called, the AI
//! model is never asked, nothing is written, no notification is sent and no run is recorded. For each
//! tool step the report gives the arguments as they would be filled in, what kind of action it is,
//! and what this job's permissions would decide (go ahead, wait for the owner's approval, or refuse).
//!
//! A step's output is not known without running it, so a later step that uses it shows a placeholder
//! (`«output of step page»`). A condition that depends on such an output can't be decided: both
//! branches are listed, each marked with the answer it needs. A loop over such an output lists its
//! steps once, for "each item".

use crate::workflow::{condition, render, render_value, Step, StepKind, Workflow, MAX_STEPS_PER_RUN};
use anyhow::{bail, Result};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::HashSet;

/// What the permission check says about one tool step.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ToolPreview {
    /// The tool is one Heron has.
    pub exists: bool,
    /// The one-line summary the approval and the activity log would show.
    pub summary: String,
    /// The action's kind ([`crate::permissions::Effect::label`]).
    pub effect: String,
    /// `allowed`, `asks` (would wait in "Waiting for you"), or `refused`.
    pub decision: String,
    /// Why it would be refused, when it would.
    pub reason: Option<String>,
}

/// One step as the dry run sees it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct DryStep {
    pub id: String,
    /// How deep inside branches and loops the step is (0 at the top).
    pub depth: usize,
    /// The step's `do`: tool, ask, agent, if, for_each, set, notify, stop.
    pub kind: String,
    /// What would happen, in a sentence.
    pub what: String,
    /// For a tool step, the permission check's answer.
    pub tool: Option<ToolPreview>,
    /// The arguments or text as they would be filled in (placeholders for unknown outputs).
    pub input: Option<String>,
    /// When the step runs only on one answer of an undecided condition: "only if \"check\" is yes".
    pub only_if: Option<String>,
}

/// The whole report.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct DryRun {
    pub steps: Vec<DryStep>,
    /// The walk ended early: a stop step, or a template error a real run would fail on.
    pub ends: Option<String>,
    /// Tool steps that would wait for the owner, and that would be refused.
    pub would_ask: usize,
    pub would_refuse: usize,
    /// A step would call the AI model (tokens would be spent in a real run).
    pub uses_model: bool,
}

struct Walk<'a> {
    preview: &'a dyn Fn(&str, &Value) -> ToolPreview,
    ctx: Value,
    /// Steps whose output is a placeholder.
    unknown: HashSet<String>,
    out: Vec<DryStep>,
    walked: usize,
}

fn placeholder(id: &str) -> Value {
    json!(format!("«output of step {id}»"))
}

fn text(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Null => String::new(),
        other => other.to_string(),
    }
}

impl Walk<'_> {
    /// Whether `template` reads the output of a step that did not really run.
    fn depends_on_unknown(&self, template: &str) -> bool {
        self.unknown.iter().any(|id| template.contains(&format!("steps.{id}.")) || template.contains(&format!("steps.{id} ")) || template.contains(&format!("steps.{id}}}")))
    }

    #[allow(clippy::too_many_arguments)]
    fn push(&mut self, step: &Step, depth: usize, only_if: &Option<String>, kind: &str, what: String, input: Option<String>, tool: Option<ToolPreview>) {
        self.out.push(DryStep { id: step.id.clone(), depth, kind: kind.into(), what, tool, input, only_if: only_if.clone() });
    }

    fn mark_unknown(&mut self, id: &str) {
        self.unknown.insert(id.to_string());
        self.ctx["steps"][id] = json!({ "out": placeholder(id) });
    }

    /// Walk `steps`. Returns false when a stop step (that surely runs) ended the walk.
    fn steps(&mut self, steps: &[Step], depth: usize, only_if: Option<String>) -> Result<bool> {
        for step in steps {
            self.walked += 1;
            if self.walked > MAX_STEPS_PER_RUN {
                bail!("a real run would stop after {MAX_STEPS_PER_RUN} steps: the automation loops too much");
            }
            match &step.kind {
                StepKind::Tool { tool, args } => {
                    let args = render_value(&self.ctx, args).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))?;
                    let p = (self.preview)(tool, &args);
                    let what = if !p.exists {
                        format!("Would fail: there is no tool called {tool}")
                    } else {
                        match p.decision.as_str() {
                            "allowed" => format!("Would use {tool}: {}", p.summary),
                            "asks" => format!("Would stop and wait for your approval to use {tool}: {}", p.summary),
                            _ => format!("Would not be allowed to use {tool}: {}", p.reason.clone().unwrap_or_default()),
                        }
                    };
                    self.push(step, depth, &only_if, "tool", what, Some(crate::util::preview(&args.to_string(), 600)), Some(p));
                    self.mark_unknown(&step.id);
                }
                StepKind::Ask { prompt } | StepKind::Agent { prompt } => {
                    let is_agent = matches!(step.kind, StepKind::Agent { .. });
                    let filled = text(&render(&self.ctx, prompt).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))?);
                    let what = if is_agent { "Would let Heron work on this, with its tools (not started in a dry run)" } else { "Would ask the AI model this (not asked in a dry run)" };
                    self.push(step, depth, &only_if, if is_agent { "agent" } else { "ask" }, what.into(), Some(crate::util::preview(&filled, 600)), None);
                    self.mark_unknown(&step.id);
                }
                StepKind::If { condition: cond, then, otherwise } => {
                    if self.depends_on_unknown(cond) {
                        self.push(step, depth, &only_if, "if", format!("Would check: {cond}. That depends on an earlier step's output, so both answers are listed."), None, None);
                        self.mark_unknown(&step.id);
                        let yes = Some(format!("only if \"{}\" is yes", step.id));
                        let no = Some(format!("only if \"{}\" is no", step.id));
                        // A stop inside an undecided branch does not end the walk: the other answer carries on.
                        self.steps(then, depth + 1, yes)?;
                        self.steps(otherwise, depth + 1, no)?;
                    } else {
                        let yes = condition(&self.ctx, cond).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))?;
                        self.push(step, depth, &only_if, "if", format!("Would check: {cond}. The answer would be {}.", if yes { "yes" } else { "no" }), None, None);
                        self.ctx["steps"][step.id.as_str()] = json!({ "out": yes });
                        if !self.steps(if yes { then } else { otherwise }, depth + 1, only_if.clone())? {
                            return Ok(false);
                        }
                    }
                }
                StepKind::ForEach { items, steps, max } => {
                    let cap = max.unwrap_or(50).min(200);
                    if self.depends_on_unknown(items) {
                        self.push(step, depth, &only_if, "for_each", format!("Would repeat these steps for each of {items} (at most {cap}). Shown once."), None, None);
                        self.mark_unknown(&step.id);
                        self.ctx["item"] = json!("«each item»");
                        self.ctx["index"] = json!("«n»");
                        self.steps(steps, depth + 1, only_if.clone())?;
                        self.ctx["item"] = Value::Null;
                    } else {
                        let list = match render(&self.ctx, items).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))? {
                            Value::Array(a) => a,
                            Value::Null => vec![],
                            other => text(&other).lines().map(str::trim).filter(|l| !l.is_empty()).map(|l| json!(l)).collect(),
                        };
                        self.push(step, depth, &only_if, "for_each", format!("Would repeat these steps for {} item(s){}", list.len().min(cap), if list.len() > cap { format!(" (of {})", list.len()) } else { String::new() }), None, None);
                        self.ctx["steps"][step.id.as_str()] = json!({ "out": list.len().min(cap) });
                        for (index, item) in list.into_iter().take(cap).enumerate() {
                            self.ctx["item"] = item;
                            self.ctx["index"] = json!(index);
                            if !self.steps(steps, depth + 1, only_if.clone())? {
                                return Ok(false);
                            }
                        }
                        self.ctx["item"] = Value::Null;
                    }
                }
                StepKind::Set { value } => {
                    let v = render_value(&self.ctx, value).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))?;
                    let shown = text(&v);
                    self.push(step, depth, &only_if, "set", "Would work out a value".into(), Some(crate::util::preview(&shown, 300)), None);
                    if self.depends_on_unknown(&value.to_string()) {
                        self.mark_unknown(&step.id);
                    } else {
                        self.ctx["steps"][step.id.as_str()] = json!({ "out": v });
                    }
                }
                StepKind::Notify { text: body, title } => {
                    let filled = text(&render(&self.ctx, body).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))?);
                    let title = match title {
                        Some(t) => Some(text(&render(&self.ctx, t).map_err(|e| anyhow::anyhow!("step \"{}\": {e}", step.id))?)),
                        None => None,
                    };
                    let what = match &title {
                        Some(t) => format!("Would tell you \"{t}\" (no notification is sent in a dry run)"),
                        None => "Would tell you this (no notification is sent in a dry run)".into(),
                    };
                    self.push(step, depth, &only_if, "notify", what, Some(crate::util::preview(&filled, 600)), None);
                    self.ctx["steps"][step.id.as_str()] = json!({ "out": filled });
                }
                StepKind::Stop { reason } => {
                    let why = if reason.is_empty() { String::new() } else { format!(" ({reason})") };
                    self.push(step, depth, &only_if, "stop", format!("Would stop here{why}"), None, None);
                    if only_if.is_none() {
                        return Ok(false);
                    }
                    return Ok(true);
                }
            }
        }
        Ok(true)
    }
}

/// Walk `workflow` without doing anything. `preview` answers, for one tool and its filled-in
/// arguments, what the permission check would decide; it must not run the tool.
pub fn dry_run(workflow: &Workflow, event: Option<&str>, preview: &dyn Fn(&str, &Value) -> ToolPreview) -> DryRun {
    let now = chrono::Local::now();
    let ctx = json!({
        "steps": {},
        "trigger": {"event": event.unwrap_or("«what set it off»")},
        "now": now.format("%Y-%m-%d %H:%M").to_string(),
        "today": now.format("%Y-%m-%d").to_string(),
        "weekday": now.format("%A").to_string(),
        "item": null,
        "index": 0,
    });
    let mut walk = Walk { preview, ctx, unknown: HashSet::new(), out: vec![], walked: 0 };
    let ends = match walk.steps(&workflow.steps, 0, None) {
        Ok(true) => None,
        Ok(false) => Some("A stop step ends the run there.".to_string()),
        Err(e) => Some(format!("A real run would fail here: {e:#}")),
    };
    let tools = || walk.out.iter().filter_map(|s| s.tool.as_ref());
    DryRun {
        would_ask: tools().filter(|t| t.decision == "asks").count(),
        would_refuse: tools().filter(|t| t.exists && t.decision == "refused").count() + tools().filter(|t| !t.exists).count(),
        uses_model: workflow.uses_model(),
        steps: walk.out.clone(),
        ends,
    }
}

/// The dry run of a saved automation, with the permissions that job runs under. `None` when there
/// is no such schedule, and an error when it is not an automation.
pub fn schedule(app: &crate::app::App, id: i64) -> Result<Option<DryRun>> {
    let Some(job) = app.store.get_schedule(id) else {
        return Ok(None);
    };
    if job.workflow.trim().is_empty() {
        bail!("This schedule is a request to Heron, not a list of steps, so there is nothing to dry run.");
    }
    let raw: Value = serde_json::from_str(&job.workflow)?;
    let workflow = Workflow::parse(&raw)?;
    let policy = job_policy(app, &job);
    let agent = app.agent(std::sync::Arc::new(crate::permissions::ParkingApprover { store: app.store.clone(), origin: job.name.clone() }));
    let ctx = agent.tool_ctx("dry-run");
    let event = job.cron.starts_with('@').then_some("«what set it off»");
    let preview = |name: &str, args: &Value| -> ToolPreview {
        if name == "delegate" {
            return ToolPreview { exists: true, summary: "hand work to a sub-agent".into(), effect: "model".into(), decision: "allowed".into(), reason: None };
        }
        let Some(tool) = agent.tools.get(name) else {
            return ToolPreview { exists: false, summary: String::new(), effect: String::new(), decision: "refused".into(), reason: Some(format!("there is no tool called {name}")) };
        };
        let summary = tool.summary(args);
        let effect = tool.risk(args, &ctx);
        let target = tool.read_target(args, &ctx);
        let call = crate::permissions::Call { tool: name, summary: &summary, effect, read_target: target.as_deref() };
        let (decision, reason) = match policy.decide(&call, &ctx) {
            crate::permissions::Verdict::Allow => ("allowed", None),
            crate::permissions::Verdict::Ask => ("asks", None),
            crate::permissions::Verdict::Deny(why) => ("refused", Some(why)),
        };
        ToolPreview { exists: true, summary, effect: effect.label().into(), decision: decision.into(), reason }
    };
    Ok(Some(dry_run(&workflow, event, &preview)))
}

/// The policy a job runs under. This mirrors the one built in `App::job_work`, so the dry run
/// answers the way the real run would. It only reads the rules; it never changes them.
fn job_policy(app: &crate::app::App, job: &crate::store::Schedule) -> crate::permissions::Policy {
    use crate::permissions::{Mode, Policy};
    app.reload_rules();
    let cfg = app.cfg();
    let grants: Vec<String> = job.allow.split('\n').map(str::trim).filter(|r| !r.is_empty()).map(String::from).collect();
    let ask = app.policy.ask_rules();
    if grants.is_empty() {
        Policy::new(Mode::parse(&cfg.permissions.daemon_mode).unwrap_or(Mode::Ask), &cfg.permissions.allow, &app.policy.deny_rules())
            .with_standing(&cfg.permissions.allow)
            .with_ask(&ask)
            .with_review(cfg.agent.local_reviewer)
    } else {
        Policy::new(Mode::Ask, &grants, &app.policy.deny_rules()).with_ask(&ask).with_review(cfg.agent.local_reviewer)
    }
}

impl DryRun {
    pub fn json(&self) -> Value {
        serde_json::to_value(self).unwrap_or(Value::Null)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::Mutex;

    fn wf(v: Value) -> Workflow {
        Workflow::parse(&v).unwrap()
    }

    /// web_fetch and list_dir are allowed, write_file asks, shell is refused. Every call is recorded,
    /// so a test can check that previewing is all that happened.
    fn previewer(seen: &Mutex<Vec<String>>) -> impl Fn(&str, &Value) -> ToolPreview + '_ {
        move |name: &str, args: &Value| {
            seen.lock().unwrap().push(format!("{name} {args}"));
            let (exists, effect, decision) = match name {
                "web_fetch" => (true, "network", "allowed"),
                "list_dir" => (true, "safe", "allowed"),
                "write_file" => (true, "write", "asks"),
                "shell" => (true, "exec", "refused"),
                _ => (false, "", "refused"),
            };
            ToolPreview { exists, summary: args.to_string(), effect: effect.into(), decision: decision.into(), reason: (decision == "refused").then(|| "switched off".to_string()) }
        }
    }

    #[test]
    fn every_step_is_described_and_no_tool_runs() {
        let seen = Mutex::new(vec![]);
        let w = wf(json!([
            {"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com/tickets"}},
            {"id": "sum", "do": "ask", "prompt": "Summarize: {{ steps.page.out }}"},
            {"id": "save", "do": "tool", "tool": "write_file", "args": {"path": "tickets.md", "content": "{{ steps.sum.out }}"}},
            {"id": "run", "do": "tool", "tool": "shell", "args": {"command": "rm -rf /tmp/x"}},
            {"id": "tell", "do": "notify", "title": "Tickets", "text": "Saved for {{ today }}"},
        ]));
        let p = previewer(&seen);
        let r = dry_run(&w, None, &p);
        assert_eq!(r.steps.iter().map(|s| s.id.as_str()).collect::<Vec<_>>(), vec!["page", "sum", "save", "run", "tell"]);
        assert!(r.steps[0].what.starts_with("Would use web_fetch"));
        assert!(r.steps[1].input.as_deref().unwrap().contains("«output of step page»"), "{:?}", r.steps[1]);
        assert!(r.steps[2].what.contains("wait for your approval"));
        assert!(r.steps[2].input.as_deref().unwrap().contains("«output of step sum»"));
        assert!(r.steps[3].what.contains("not be allowed"));
        assert!(r.steps[4].what.contains("\"Tickets\"") && r.steps[4].input.as_deref().unwrap().starts_with("Saved for 20"));
        assert_eq!((r.would_ask, r.would_refuse, r.uses_model), (1, 1, true));
        assert!(r.ends.is_none());
        // Only the three tool steps were previewed; nothing else was called.
        assert_eq!(seen.lock().unwrap().len(), 3);
    }

    #[test]
    fn an_undecided_condition_lists_both_branches_and_a_known_one_follows_its_answer() {
        let seen = Mutex::new(vec![]);
        let p = previewer(&seen);
        let w = wf(json!([
            {"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com"}},
            {"id": "check", "do": "if", "condition": "{{ steps.page.out }} contains \"sold out\"",
             "then": [{"id": "wait", "do": "stop", "reason": "still sold out"}],
             "else": [{"id": "buy", "do": "notify", "text": "Tickets are available"}]},
            {"id": "n", "do": "set", "value": 12},
            {"id": "big", "do": "if", "condition": "{{ steps.n.out }} > 10", "then": [{"id": "yes", "do": "notify", "text": "big"}], "else": [{"id": "no", "do": "notify", "text": "small"}]},
        ]));
        let r = dry_run(&w, None, &p);
        let ids: Vec<&str> = r.steps.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, vec!["page", "check", "wait", "buy", "n", "big", "yes"], "a stop inside an undecided branch does not end the walk");
        assert_eq!(r.steps[2].only_if.as_deref(), Some("only if \"check\" is yes"));
        assert_eq!(r.steps[3].only_if.as_deref(), Some("only if \"check\" is no"));
        assert!(r.steps[5].what.ends_with("The answer would be yes."));
        assert!(r.steps[6].only_if.is_none());
    }

    #[test]
    fn loops_stops_and_template_errors() {
        let seen = Mutex::new(vec![]);
        let p = previewer(&seen);
        // A loop over a known list runs its steps per item; over an unknown output, once.
        let w = wf(json!([
            {"id": "s", "do": "set", "value": ["a.md", "b.md"]},
            {"id": "each", "do": "for_each", "items": "{{ steps.s.out }}", "steps": [{"id": "w", "do": "tool", "tool": "write_file", "args": {"path": "{{ item }}"}}]},
            {"id": "files", "do": "tool", "tool": "list_dir", "args": {"path": "."}},
            {"id": "every", "do": "for_each", "items": "{{ steps.files.out | lines }}", "steps": [{"id": "x", "do": "tool", "tool": "write_file", "args": {"path": "{{ item }}"}}]},
            {"id": "end", "do": "stop"},
            {"id": "never", "do": "notify", "text": "unreachable"},
        ]));
        let r = dry_run(&w, None, &p);
        let ids: Vec<&str> = r.steps.iter().map(|s| s.id.as_str()).collect();
        assert_eq!(ids, vec!["s", "each", "w", "w", "files", "every", "x", "end"]);
        assert!(r.steps[2].input.as_deref().unwrap().contains("a.md") && r.steps[3].input.as_deref().unwrap().contains("b.md"));
        assert!(r.steps[6].input.as_deref().unwrap().contains("«each item»"));
        assert_eq!(r.ends.as_deref(), Some("A stop step ends the run there."));
        assert_eq!(r.would_ask, 3);

        // A template a real run could not fill ends the walk with the reason, and an unknown tool is a refusal.
        let r = dry_run(&wf(json!([{"id": "t", "do": "tool", "tool": "teleport"}, {"id": "n", "do": "notify", "text": "{{ steps.nope.out }}"}])), None, &p);
        assert!(r.steps[0].what.contains("no tool called teleport"));
        assert_eq!(r.would_refuse, 1);
        assert!(r.ends.as_deref().unwrap().contains("would fail here"), "{:?}", r.ends);
    }
}

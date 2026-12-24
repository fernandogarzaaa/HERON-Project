//! A dry run of a saved automation: what each step would do, with nothing done.
//!
//! The steps are walked the way [`crate::workflow::run`] walks them, but no tool is called, the AI
//! model is never asked, nothing is sent and no run is recorded. For each tool step the report says
//! what this job's own permissions would decide: go ahead, wait for the owner, or refuse. The answer
//! comes from the same policy a real run uses ([`crate::app::App::job_policy`]), and it follows the
//! run's state: once a step brings in outside content, later steps that send something out ask.
//!
//! What a step returns is not known without running it, so a later step that uses it shows a
//! placeholder (`«output of step page»`). A condition on such a value can't be decided: both branches
//! are listed, each marked with the answer it needs. A loop over one lists its steps once.
//!
//! A real run ends at the first step that has to wait or is refused. The steps after it are still
//! listed, marked as not reached, so the owner can see everything the job would need.

use crate::permissions::{Call, Effect, Verdict};
use crate::util::{preview, redact_secrets};
use crate::workflow::{as_text, condition, render, Step, StepKind, Workflow, DEFAULT_LOOP_MAX, MAX_STEPS_PER_RUN};
use anyhow::{anyhow, bail, Result};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::{BTreeSet, HashMap};
use std::sync::atomic::Ordering::SeqCst;

/// Longest report. A list of steps this long is no use to a reader.
const MAX_LISTED: usize = 1000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Decision {
    /// The step goes ahead by itself.
    Allowed,
    /// The step is saved for the owner to approve, and the run ends there.
    Asks,
    /// The step can't happen: the rules refuse it, or there is no such tool.
    Refused,
}

/// What the permission check says about one tool step.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ToolCheck {
    pub decision: Decision,
    /// The line an approval and the activity log would show.
    pub summary: String,
    /// The kind of action ([`Effect::label`]).
    pub effect: String,
    /// Why it would be refused, or why it asks when it otherwise would not.
    pub reason: Option<String>,
}

/// One step as the dry run sees it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct DryStep {
    pub id: String,
    /// How deep inside branches and loops the step is (0 at the top).
    pub depth: usize,
    /// The step's `do`: tool, ask, agent, if, for_each, set, notify, stop.
    pub kind: &'static str,
    /// What would happen, in a sentence.
    pub what: String,
    /// The arguments or text as they would be filled in.
    pub input: Option<String>,
    pub check: Option<ToolCheck>,
    /// What has to hold for the step to run, when the dry run can't tell: `"check" is yes`.
    pub only_if: Option<String>,
    /// False when a step before it would already have ended the run.
    pub reached: bool,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct DryRun {
    pub steps: Vec<DryStep>,
    /// The step no run gets past, and why.
    pub ends_at: Option<String>,
    pub ends: Option<String>,
    /// Tool steps that would wait for the owner, and that would be refused. Unreached ones count too.
    pub would_ask: usize,
    pub would_refuse: usize,
    /// A step would call the AI model.
    pub uses_model: bool,
}

/// What the walk asks about a step. The answers must not carry the step out.
trait Checks {
    fn tool(&self, name: &str, args: &Value) -> ToolCheck;
    /// An `agent` step went by. It may have read anything.
    fn agent_ran(&self);
    /// Why a step that calls the model would be held on a scheduled run, if it would.
    fn model_held(&self) -> Option<String>;
}

/// A step's answer that only a real run would know. `text` is true when it is surely plain text, so a
/// path into it (`steps.page.out.title`) fails in a real run as well.
struct Unknown {
    text: bool,
}

struct Ending {
    step: String,
    why: String,
}

struct Walk<'a> {
    checks: &'a dyn Checks,
    ctx: Value,
    unknown: HashMap<String, Unknown>,
    item_unknown: bool,
    event_unknown: bool,
    out: Vec<DryStep>,
    walked: usize,
    /// Set once a step that surely runs has to wait or is refused.
    blocked: Option<Ending>,
    /// Steps that may have ended the run before the current one.
    may_end: BTreeSet<String>,
    branch: Vec<String>,
}

/// The `{{ … }}` expressions in a template.
fn expressions(template: &str) -> Vec<&str> {
    let mut out = vec![];
    let mut rest = template;
    while let Some(start) = rest.find("{{") {
        let Some(len) = rest[start..].find("}}") else { break };
        out.push(&rest[start + 2..start + len]);
        rest = &rest[start + len + 2..];
    }
    out
}

fn step_ids(steps: &[Step], out: &mut Vec<String>) {
    for s in steps {
        out.push(s.id.clone());
        match &s.kind {
            StepKind::If { then, otherwise, .. } => {
                step_ids(then, out);
                step_ids(otherwise, out);
            }
            StepKind::ForEach { steps, .. } => step_ids(steps, out),
            _ => {}
        }
    }
}

impl Walk<'_> {
    /// The placeholder for an expression that reads something only a real run knows. `None` when the
    /// value is known here, or when a real run could not read it either.
    fn placeholder(&self, expr: &str) -> Option<String> {
        let path: Vec<&str> = expr.split('|').next().unwrap_or("").split('.').map(str::trim).collect();
        match path[..] {
            ["steps"] if !self.unknown.is_empty() => Some("«output of earlier steps»".into()),
            ["steps", id, ref rest @ ..] => {
                let unknown = self.unknown.get(id)?;
                let readable = match rest {
                    [] => true,
                    ["out"] => true,
                    ["out", ..] => !unknown.text,
                    _ => false,
                };
                readable.then(|| format!("«output of step {id}»"))
            }
            ["item", ..] if self.item_unknown => Some("«each item»".into()),
            ["index"] if self.item_unknown => Some("«its number»".into()),
            ["trigger"] | ["trigger", "event"] if self.event_unknown => Some("«what set it off»".into()),
            _ => None,
        }
    }

    fn is_unknown(&self, template: &str) -> bool {
        expressions(template).iter().any(|e| self.placeholder(e).is_some())
    }

    fn is_unknown_value(&self, v: &Value) -> bool {
        let mut texts = vec![];
        crate::workflow::collect_strings(v, &mut texts);
        texts.iter().any(|t| self.is_unknown(t))
    }

    /// [`render`], with placeholders for what is not known.
    fn fill(&self, template: &str) -> Result<Value> {
        if !self.is_unknown(template) {
            return render(&self.ctx, template);
        }
        let mut out = String::new();
        let mut rest = template;
        while let Some(start) = rest.find("{{") {
            out.push_str(&rest[..start]);
            let end = start + rest[start..].find("}}").ok_or_else(|| anyhow!("a \"{{{{\" is never closed in: {template}"))?;
            match self.placeholder(&rest[start + 2..end]) {
                Some(p) => out.push_str(&p),
                None => out.push_str(&as_text(&render(&self.ctx, &rest[start..end + 2])?)),
            }
            rest = &rest[end + 2..];
        }
        out.push_str(rest);
        Ok(Value::String(out))
    }

    fn fill_value(&self, v: &Value) -> Result<Value> {
        Ok(match v {
            Value::String(s) => self.fill(s)?,
            Value::Array(a) => Value::Array(a.iter().map(|x| self.fill_value(x)).collect::<Result<_>>()?),
            Value::Object(m) => Value::Object(m.iter().map(|(k, x)| Ok((k.clone(), self.fill_value(x)?))).collect::<Result<_>>()?),
            other => other.clone(),
        })
    }

    fn know(&mut self, id: &str, out: Value) {
        self.unknown.remove(id);
        self.ctx["steps"][id] = json!({ "out": out });
    }

    fn forget(&mut self, id: &str, text: bool) {
        self.unknown.insert(id.to_string(), Unknown { text });
        // Present, so a bad path into it gives the error a real run gives.
        self.ctx["steps"][id] = json!({ "out": "" });
    }

    fn only_if(&self) -> Option<String> {
        let mut parts = self.branch.clone();
        parts.extend(self.may_end.iter().map(|id| format!("the run did not end at \"{id}\"")));
        (!parts.is_empty()).then(|| parts.join(", and "))
    }

    fn list(&mut self, step: &Step, depth: usize, kind: &'static str, what: String, input: Option<&str>, check: Option<ToolCheck>) -> Result<()> {
        if self.out.len() >= MAX_LISTED {
            bail!("this automation has more than {MAX_LISTED} steps to list");
        }
        let input = input.map(|t| redact_secrets(&preview(t, 600)));
        self.out.push(DryStep { id: step.id.clone(), depth, kind, what, input, check, only_if: self.only_if(), reached: self.blocked.is_none() });
        Ok(())
    }

    fn block(&mut self, step: &Step, why: String) {
        if self.blocked.is_none() {
            self.blocked = Some(Ending { step: step.id.clone(), why });
        }
    }

    /// Walk `steps`. An ending means nothing after them runs, whatever the owner answers.
    fn steps(&mut self, steps: &[Step], depth: usize) -> Result<Option<Ending>> {
        for step in steps {
            self.walked += 1;
            if self.walked > MAX_STEPS_PER_RUN {
                return Ok(Some(Ending { step: step.id.clone(), why: format!("A real run stops here: it allows {MAX_STEPS_PER_RUN} steps, and this automation needs more.") }));
            }
            let listed = self.out.len();
            match self.step(step, depth) {
                Ok(None) => {}
                Ok(ending) => return Ok(ending),
                // The report itself is full.
                Err(e) if self.out.len() >= MAX_LISTED => return Err(e),
                Err(e) => {
                    let why = format!("Would fail here: {e:#}");
                    if self.out.len() == listed {
                        self.list(step, depth, kind_of(&step.kind), why.clone(), None, None)?;
                    }
                    return Ok(Some(Ending { step: step.id.clone(), why }));
                }
            }
        }
        Ok(None)
    }

    fn step(&mut self, step: &Step, depth: usize) -> Result<Option<Ending>> {
        let kind = kind_of(&step.kind);
        match &step.kind {
            StepKind::Tool { tool, args } => {
                let args = self.fill_value(args)?;
                let check = self.checks.tool(tool, &args);
                let summary = preview(&check.summary, 200);
                let why = check.reason.as_ref().map(|r| format!(" ({r})")).unwrap_or_default();
                let what = match check.decision {
                    Decision::Allowed => format!("Would use {tool}: {summary}"),
                    Decision::Asks => format!("Would wait for your approval to use {tool}: {summary}{why}"),
                    Decision::Refused => format!("Would not be allowed to use {tool}{why}"),
                };
                // The verdict can change with the real value, where the value is part of what is judged.
                let what = if check.decision != Decision::Refused && check.summary.contains('«') { format!("{what}. Checked again when the real value is known.") } else { what };
                let decision = check.decision;
                self.list(step, depth, kind, what, Some(&args.to_string()), Some(check))?;
                match decision {
                    Decision::Allowed => {}
                    Decision::Asks => self.block(step, "The run ends here until you approve. Approving carries out this step only.".into()),
                    Decision::Refused => self.block(step, "The run fails here.".into()),
                }
                self.forget(&step.id, true);
            }
            StepKind::Ask { prompt } | StepKind::Agent { prompt } => {
                let is_agent = kind == "agent";
                let text = as_text(&self.fill(prompt)?);
                let held = self.checks.model_held();
                let what = match (&held, is_agent) {
                    (Some(why), _) => format!("Would wait for you: {why}"),
                    (None, true) => "Would let Heron work on this. Each action it takes is checked when it runs.".into(),
                    (None, false) => "Would ask the AI model this.".into(),
                };
                self.list(step, depth, kind, what, Some(&text), None)?;
                if held.is_some() {
                    self.block(step, "On its schedule the run waits here for you. Run now still works.".into());
                }
                if is_agent {
                    self.checks.agent_ran();
                }
                self.forget(&step.id, true);
            }
            StepKind::If { condition: cond, then, otherwise } => {
                if self.is_unknown(cond) {
                    self.list(step, depth, kind, format!("Would check: {cond}. Only a real run knows the answer, so both are listed."), None, None)?;
                    return self.both(step, then, otherwise, depth);
                }
                let yes = condition(&self.ctx, cond)?;
                self.list(step, depth, kind, format!("Would check: {cond}. The answer is {}.", if yes { "yes" } else { "no" }), None, None)?;
                self.know(&step.id, json!(yes));
                return self.steps(if yes { then } else { otherwise }, depth + 1);
            }
            StepKind::ForEach { items, steps, max } => {
                let cap = max.unwrap_or(DEFAULT_LOOP_MAX).min(DEFAULT_LOOP_MAX * 4);
                if self.is_unknown(items) {
                    self.list(step, depth, kind, format!("Would repeat these steps for each of {items}, at most {cap} times. Listed once."), None, None)?;
                    return self.each_unknown(step, steps, depth);
                }
                let list = match render(&self.ctx, items)? {
                    Value::Array(a) => a,
                    Value::Null => vec![],
                    other => as_text(&other).lines().map(str::trim).filter(|l| !l.is_empty()).map(|l| json!(l)).collect(),
                };
                let (all, n) = (list.len(), list.len().min(cap));
                let of = if all > n { format!(" (the first of {all})") } else { String::new() };
                self.list(step, depth, kind, format!("Would repeat these steps {n} time{}{of}.", if n == 1 { "" } else { "s" }), None, None)?;
                self.know(&step.id, json!(n));
                let outer = (self.ctx["item"].clone(), self.ctx["index"].clone(), std::mem::replace(&mut self.item_unknown, false));
                for (index, item) in list.into_iter().take(n).enumerate() {
                    self.ctx["item"] = item;
                    self.ctx["index"] = json!(index);
                    if let Some(end) = self.steps(steps, depth + 1)? {
                        return Ok(Some(end));
                    }
                }
                (self.ctx["item"], self.ctx["index"], self.item_unknown) = outer;
            }
            StepKind::Set { value } => {
                let v = self.fill_value(value)?;
                self.list(step, depth, kind, "Would keep this value for later steps.".into(), Some(&as_text(&v)), None)?;
                if self.is_unknown_value(value) {
                    self.forget(&step.id, false);
                } else {
                    self.know(&step.id, v);
                }
            }
            StepKind::Notify { text, title } => {
                let body = self.fill(text)?;
                let what = match title {
                    Some(t) => format!("Would tell you \"{}\".", preview(&as_text(&self.fill(t)?), 200)),
                    None => "Would tell you this.".into(),
                };
                self.list(step, depth, kind, what, Some(&as_text(&body)), None)?;
                if self.is_unknown(text) {
                    self.forget(&step.id, true);
                } else {
                    self.know(&step.id, body);
                }
            }
            StepKind::Stop { reason } => {
                let why = if reason.is_empty() { "Would stop here.".to_string() } else { format!("Would stop here: {reason}") };
                self.list(step, depth, kind, why.clone(), None, None)?;
                return Ok(Some(Ending { step: step.id.clone(), why }));
            }
        }
        Ok(None)
    }

    /// List both branches of a condition only a real run can decide.
    fn both(&mut self, step: &Step, then: &[Step], otherwise: &[Step], depth: usize) -> Result<Option<Ending>> {
        self.forget(&step.id, true);
        let (walked, before) = (self.walked, self.may_end.clone());
        let already = self.blocked.is_some();
        let mut may_end = before.clone();
        let mut fewest = usize::MAX;
        // For each branch: how it surely ends, and whether that leaves later steps worth listing.
        let mut ends = vec![];
        for (branch, answer) in [(then, "yes"), (otherwise, "no")] {
            self.walked = walked;
            self.may_end = before.clone();
            self.branch.push(format!("\"{}\" is {answer}", step.id));
            let end = self.steps(branch, depth + 1);
            self.branch.pop();
            let end = end?;
            fewest = fewest.min(self.walked);
            may_end.append(&mut self.may_end);
            let blocked = if already { None } else { self.blocked.take() };
            // Blocked first, then stopped: the block is what ends a real run.
            let for_good = end.is_some();
            ends.push(blocked.or(end).map(|e| (e, for_good)));
        }
        self.walked = fewest;
        self.may_end = may_end;
        // Whether these steps ran depends on the answer, so what they returned does too.
        let mut inside = vec![];
        step_ids(then, &mut inside);
        step_ids(otherwise, &mut inside);
        inside.iter().for_each(|id| self.forget(id, false));

        let no = ends.pop().flatten();
        let yes = ends.pop().flatten();
        match (yes, no) {
            (Some((a, a_done)), Some((b, b_done))) => {
                let end = Ending { step: step.id.clone(), why: format!("The run ends whatever the answer: at \"{}\" or at \"{}\".", a.step, b.step) };
                if a_done && b_done {
                    return Ok(Some(end));
                }
                if !already {
                    self.blocked = Some(end);
                }
            }
            (Some((e, _)), None) | (None, Some((e, _))) => {
                self.may_end.insert(e.step);
            }
            (None, None) => {}
        }
        Ok(None)
    }

    /// List a loop's steps once, for a list only a real run knows. It may be empty, so nothing in it
    /// surely ends the run.
    fn each_unknown(&mut self, step: &Step, steps: &[Step], depth: usize) -> Result<Option<Ending>> {
        self.forget(&step.id, true);
        let already = self.blocked.is_some();
        let outer = std::mem::replace(&mut self.item_unknown, true);
        let walked = self.walked;
        let end = self.steps(steps, depth + 1)?;
        self.walked = walked;
        self.item_unknown = outer;
        let blocked = if already { None } else { self.blocked.take() };
        if let Some(e) = blocked.or(end) {
            self.may_end.insert(e.step);
        }
        let mut inside = vec![];
        step_ids(steps, &mut inside);
        inside.iter().for_each(|id| self.forget(id, false));
        Ok(None)
    }
}

fn kind_of(kind: &StepKind) -> &'static str {
    match kind {
        StepKind::Tool { .. } => "tool",
        StepKind::Ask { .. } => "ask",
        StepKind::Agent { .. } => "agent",
        StepKind::If { .. } => "if",
        StepKind::ForEach { .. } => "for_each",
        StepKind::Set { .. } => "set",
        StepKind::Notify { .. } => "notify",
        StepKind::Stop { .. } => "stop",
    }
}

/// Walk `workflow` as if it ran at `at`. `event` is what set it off: `Some` when the text is not known
/// yet, `None` for a plain schedule.
fn walk(workflow: &Workflow, checks: &dyn Checks, at: chrono::DateTime<chrono::Local>, has_event: bool) -> Result<DryRun> {
    let mut walk = Walk {
        checks,
        ctx: crate::workflow::start_context(at, ""),
        unknown: HashMap::new(),
        item_unknown: false,
        event_unknown: has_event,
        out: vec![],
        walked: 0,
        blocked: None,
        may_end: BTreeSet::new(),
        branch: vec![],
    };
    let end = walk.steps(&workflow.steps, 0)?;
    let end = walk.blocked.take().or(end);
    let count = |d: Decision| walk.out.iter().filter(|s| s.check.as_ref().is_some_and(|c| c.decision == d)).count();
    let (would_ask, would_refuse) = (count(Decision::Asks), count(Decision::Refused));
    let (ends_at, ends) = end.map(|e| (e.step, e.why)).unzip();
    Ok(DryRun { would_ask, would_refuse, uses_model: workflow.uses_model(), steps: walk.out, ends_at, ends })
}

/// The permission check of one job, against a store of its own. The check notes in the store when a
/// credential would be read, and that note must not outlive the dry run or touch the real one.
struct JobChecks {
    agent: crate::agent::Agent,
    policy: crate::permissions::Policy,
    ctx: crate::tools::ToolCtx,
    /// The same run before any outside content, to say when that is why a step asks.
    clean: crate::tools::ToolCtx,
    held: Option<String>,
}

impl JobChecks {
    fn new(app: &crate::app::App, job: &crate::store::Schedule, opts: &crate::job_opts::JobOpts, has_event: bool) -> Result<Self> {
        let store = crate::store::Store::in_memory()?;
        let agent = app.agent(std::sync::Arc::new(crate::permissions::ParkingApprover { store: store.clone(), origin: job.name.clone() }));
        let ctx = || -> Result<crate::tools::ToolCtx> {
            let session = store.create_session("dry run", crate::agent::Origin::Automation.as_str())?;
            let mut ctx = agent.tool_ctx(&session);
            ctx.store = store.clone();
            crate::app::note_owner_urls(&ctx.seen_urls, &job.workflow, opts.imported);
            Ok(ctx)
        };
        let (ctx, clean) = (ctx()?, ctx()?);
        // As in a real run: what set it off, and a recipe someone else wrote, are outside content.
        ctx.tainted.store(has_event || opts.imported, SeqCst);
        let held = app.blocks_unattended_model(false).then(|| "a scheduled run may not call the AI model with the current model settings".to_string());
        Ok(Self { policy: app.job_policy(job), agent, ctx, clean, held })
    }
}

impl Checks for JobChecks {
    fn tool(&self, name: &str, args: &Value) -> ToolCheck {
        // Both hand the work on: the calls made inside are checked one by one when they happen.
        if name == crate::agent::DELEGATE || (name == crate::code_mode::RUN_PROGRAM && self.ctx.cfg.agent.code_mode) {
            self.ctx.tainted.store(true, SeqCst);
            return ToolCheck { decision: Decision::Allowed, summary: "each action it takes is checked when it runs".into(), effect: "agent".into(), reason: None };
        }
        let Some(tool) = self.agent.tools.get(name) else {
            return ToolCheck { decision: Decision::Refused, summary: String::new(), effect: String::new(), reason: Some("there is no such tool right now".into()) };
        };
        let summary = tool.summary(args);
        let decide = |ctx: &crate::tools::ToolCtx| {
            let (effect, target) = (tool.risk(args, ctx), tool.read_target(args, ctx));
            (effect, self.policy.decide(&Call { tool: name, summary: &summary, effect, read_target: target.as_deref() }, ctx))
        };
        let exposed = crate::egress::gate::exposed(&self.ctx);
        let (effect, verdict) = decide(&self.ctx);
        let (decision, reason) = match verdict {
            Verdict::Allow => (Decision::Allowed, None),
            Verdict::Deny(why) => (Decision::Refused, Some(why)),
            Verdict::Ask => {
                let because = exposed && !matches!(effect, Effect::SensitiveRead | Effect::SensitiveWrite) && decide(&self.clean).1 == Verdict::Allow;
                (Decision::Asks, because.then(|| "because the run has outside content or a secret in it by then".to_string()))
            }
        };
        // Which of these return outside content depends on what they find, so they are taken to.
        let may_be_outside = ["upcoming_events", "session_search", crate::context_arch::READ_TOOL].contains(&name);
        if decision != Decision::Refused && (tool.untrusted_output() || may_be_outside || crate::vm::shell_output_is_untrusted(name, self.ctx.cfg.agent.shell_target())) {
            self.ctx.tainted.store(true, SeqCst);
        }
        ToolCheck { decision, summary, effect: effect.label().into(), reason }
    }

    fn agent_ran(&self) {
        self.ctx.tainted.store(true, SeqCst);
    }

    fn model_held(&self) -> Option<String> {
        self.held.clone()
    }
}

/// The dry run of a saved automation, as its next scheduled run would go. An error when the job is a
/// plain request, which has no steps to list.
pub fn schedule(app: &crate::app::App, job: &crate::store::Schedule) -> Result<DryRun> {
    if !crate::job_opts::runs_as_automation(&job.workflow) {
        bail!("This job is a request in your words, not a list of steps, so there is nothing to list.");
    }
    let raw: Value = serde_json::from_str(&job.workflow)?;
    let opts = crate::job_opts::JobOpts::from_value(&raw);
    let workflow = Workflow::parse(&raw)?;
    opts.ensure_script_only(&workflow)?;
    // An earlier job's result, when there is one, reaches the run as its event.
    let earlier = opts.context_from.filter(|id| *id != job.id).and_then(|id| app.store.get_schedule(id)).is_some_and(|s| s.last_result.is_some());
    let has_event = job.cron.starts_with('@') || earlier;
    let now = chrono::Local::now();
    let next = job.next_run.and_then(|t| chrono::DateTime::from_timestamp(t, 0)).map(|t| t.with_timezone(&chrono::Local));
    let at = next.filter(|t| *t > now).unwrap_or(now);
    walk(&workflow, &JobChecks::new(app, job, &opts, has_event)?, at, has_event)
}

impl DryRun {
    /// The report as text, for the command line.
    pub fn text(&self) -> String {
        let mut out = String::new();
        for s in &self.steps {
            let pad = "  ".repeat(s.depth);
            let skipped = if s.reached { "" } else { " [not reached]" };
            out.push_str(&format!("{pad}{}  {}{skipped}\n", s.id, s.what));
            if let Some(only_if) = &s.only_if {
                out.push_str(&format!("{pad}    only if {only_if}\n"));
            }
        }
        match (&self.ends_at, &self.ends) {
            (Some(id), Some(why)) => out.push_str(&format!("\nGoes no further than \"{id}\". {why}\n")),
            _ => out.push_str("\nNothing here surely ends the run early.\n"),
        }
        out.push_str("Nothing was done.\n");
        out
    }
}

#[cfg(test)]
mod tests;

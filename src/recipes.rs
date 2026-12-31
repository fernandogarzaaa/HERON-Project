//! Heron recipes: shareable automation templates (Phase 2).
//!
//! A recipe is an automation ([`crate::workflow`]) with a name, a schedule and placeholders, written as
//! JSON or TOML so it can be shared as a file:
//!
//! ```json
//! { "recipe": 1, "name": "Watch a page", "when": "every 2h",
//!   "placeholders": [{"name": "url", "label": "Page to watch", "example": "https://…"}],
//!   "steps": [{"id": "page", "do": "tool", "tool": "web_fetch", "args": {"url": "[[url]]"}}] }
//! ```
//!
//! `[[name]]` is filled once, at import, with the owner's value. It is a different syntax from the
//! run-time templates (`{{ steps.page.out }}`), which are left alone, and a value may not hold `{{`
//! or `}}`, so a value can never smuggle in a run-time template. A value is put in once and never
//! read again, so a literal `[[` or `]]` in it is only text.
//!
//! Importing is three steps, and nothing is granted along the way:
//!
//! 1. **Preview** ([`preview`]): what the recipe does, step by step, and the permissions it needs, as
//!    Heron classifies each tool call itself (a recipe's own claims about itself are never read).
//! 2. **Dry run** ([`dry_run`]): the automation runs against a host that calls no tool and no model,
//!    so templates, branches and loops are checked and the owner sees what each step would do. It
//!    returns a `check` that names exactly the filled recipe it ran.
//! 3. **Import** ([`import`]): only with the `check` of a dry run of the same filled recipe. It is
//!    saved as a schedule that is **off**, with **no** permissions (`allow` empty), whatever the file
//!    says: the owner turns it on in Schedules, and grants anything more there, as for any job.

use crate::app::App;
use crate::permissions::Effect;
use crate::workflow::{Host, RunRecord, Step, StepKind, Workflow};
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};

/// The recipe format this Heron reads and writes.
pub const FORMAT: u32 = 1;

/// A recipe file is at most this big.
const MAX_TEXT: usize = 64 * 1024;

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Placeholder {
    pub name: String,
    #[serde(default)]
    pub label: String,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub example: String,
    /// `string` (the default), `number` or `boolean`. Older recipes have none.
    #[serde(default, rename = "type", skip_serializing_if = "Option::is_none")]
    pub kind: Option<String>,
    /// A placeholder is required unless this says otherwise.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub required: Option<bool>,
    /// A JSON scalar used when the owner gives no value.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub default: Option<Value>,
}

impl Placeholder {
    fn kind(&self) -> &str {
        self.kind.as_deref().unwrap_or("string")
    }

    /// The default as text, as `[[name]]` is filled.
    fn default_text(&self) -> Option<String> {
        match self.default.as_ref()? {
            Value::String(s) => Some(s.clone()),
            Value::Null => None,
            other => Some(other.to_string()),
        }
    }

    /// The owner's value, or the default; an optional placeholder with neither is empty.
    fn effective(&self, values: &BTreeMap<String, String>) -> Option<String> {
        match values.get(&self.name).map(|v| v.trim()).filter(|v| !v.is_empty()) {
            Some(v) => Some(v.to_string()),
            None => self.default_text().or_else(|| (self.required == Some(false)).then(String::new)),
        }
    }

    /// The value as its declared type, or why it is not one.
    fn typed(&self, text: &str) -> Result<Value> {
        Ok(match self.kind() {
            "number" if text.is_empty() => Value::Null,
            "number" => {
                let n: f64 = text.parse().ok().filter(|n: &f64| n.is_finite()).ok_or_else(|| anyhow!("the value for [[{}]] must be a number", self.name))?;
                json!(n)
            }
            "boolean" if text.is_empty() => Value::Null,
            "boolean" => match text {
                "true" => json!(true),
                "false" => json!(false),
                _ => bail!("the value for [[{}]] must be true or false", self.name),
            },
            _ => json!(text),
        })
    }
}

#[derive(Debug, Clone, Serialize, Deserialize, PartialEq)]
pub struct Recipe {
    pub recipe: u32,
    pub name: String,
    #[serde(default)]
    pub description: String,
    pub when: String,
    #[serde(default)]
    pub placeholders: Vec<Placeholder>,
    pub steps: Vec<Value>,
    /// Acceptance checks a run of this recipe is verified against. Empty for older recipes: a run
    /// with none is Completed, never Verified.
    #[serde(default)]
    pub criteria: Vec<crate::intelligence::Criterion>,
}

/// One of the recipes that ship with Heron.
pub struct Bundled {
    pub id: &'static str,
    pub text: &'static str,
}

pub const BUNDLED: [Bundled; 3] = [
    Bundled { id: "ticket-watch", text: include_str!("recipes/ticket-watch.json") },
    Bundled { id: "morning-agenda", text: include_str!("recipes/morning-agenda.json") },
    Bundled { id: "topic-digest", text: include_str!("recipes/topic-digest.json") },
];

pub fn bundled(id: &str) -> Option<&'static str> {
    BUNDLED.iter().find(|b| b.id == id).map(|b| b.text)
}

fn placeholder_names(text: &str) -> Vec<String> {
    let mut out = vec![];
    let mut rest = text;
    while let Some(start) = rest.find("[[") {
        let after = &rest[start + 2..];
        match after.find("]]") {
            Some(end) => {
                out.push(after[..end].trim().to_string());
                rest = &after[end + 2..];
            }
            None => break,
        }
    }
    out
}

fn strings_in(v: &Value, out: &mut Vec<String>) {
    match v {
        Value::String(s) => out.push(s.clone()),
        Value::Array(a) => a.iter().for_each(|x| strings_in(x, out)),
        Value::Object(m) => m.values().for_each(|x| strings_in(x, out)),
        _ => {}
    }
}

fn fill_text(text: &str, values: &BTreeMap<String, String>) -> Result<String> {
    let mut out = String::new();
    let mut rest = text;
    while let Some(start) = rest.find("[[") {
        out.push_str(&rest[..start]);
        let after = &rest[start + 2..];
        let end = after.find("]]").ok_or_else(|| anyhow!("a \"[[\" is never closed in: {text}"))?;
        let name = after[..end].trim();
        out.push_str(values.get(name).ok_or_else(|| anyhow!("no value for [[{name}]]"))?);
        rest = &after[end + 2..];
    }
    out.push_str(rest);
    Ok(out)
}

/// The placeholder that stands for a literal `[[` in an exported recipe.
const LITERAL_OPEN: &str = "literal_open";

/// Replace every literal `[[` in a string with `[[literal_open]]`, so the export declares it and a
/// fill puts the same text back. Returns whether anything was replaced.
fn escape_open(v: &mut Value) -> bool {
    match v {
        Value::String(s) if s.contains("[[") => {
            *s = s.replace("[[", &format!("[[{LITERAL_OPEN}]]"));
            true
        }
        Value::Array(a) => a.iter_mut().fold(false, |any, x| escape_open(x) | any),
        Value::Object(m) => m.values_mut().fold(false, |any, x| escape_open(x) | any),
        _ => false,
    }
}

/// A finished plan's steps with a blank for each input they read, and those blanks. The inputs' values
/// stay out of the recipe. An input that a blank can't stand for is refused, with the reason.
pub(crate) fn blanks_for_inputs(mut steps: Value, inputs: &Value) -> Result<(Value, Vec<Placeholder>)> {
    fn blank(text: &str, condition: bool, inputs: &Value, found: &mut BTreeMap<String, Placeholder>) -> Result<String> {
        let mut out = text.to_string();
        for expr in crate::workflow::expressions(text) {
            let path = crate::workflow::path_of(expr);
            if path[0] != "inputs" {
                continue;
            }
            let shown = expr.trim();
            let kind = match path[..] {
                ["inputs", name] if !expr.contains('|') && name != "event" && valid_name(name) => match &inputs[name] {
                    Value::String(_) => Some("string"),
                    Value::Number(_) => Some("number"),
                    Value::Bool(_) => Some("boolean"),
                    _ => None,
                },
                _ => None,
            };
            let Some(kind) = kind else {
                bail!("a recipe can only ask for single inputs, such as {{{{ inputs.file }}}}, and this plan reads {{{{ {shown} }}}}. Change that step, then save it again");
            };
            let whole = format!("{{{{{expr}}}}}");
            if condition || (kind != "string" && text.trim() == whole) {
                bail!("this plan needs {{{{ {shown} }}}} as it is in a {}, and a recipe's inputs are filled in as text. Change that step, then save it again", if condition { "condition" } else { "number or a yes or no" });
            }
            out = out.replace(&whole, &format!("[[{}]]", path[1]));
            found.entry(path[1].to_string()).or_insert_with(|| Placeholder { name: path[1].into(), label: path[1].replace('_', " "), example: String::new(), kind: Some(kind.into()), required: Some(true), default: None });
        }
        Ok(out)
    }
    fn walk(v: &mut Value, condition: bool, inputs: &Value, found: &mut BTreeMap<String, Placeholder>) -> Result<()> {
        match v {
            Value::String(s) => *s = blank(s, condition, inputs, found)?,
            Value::Array(a) => a.iter_mut().try_for_each(|x| walk(x, condition, inputs, found))?,
            Value::Object(m) => {
                let step = m.contains_key("do");
                m.iter_mut().try_for_each(|(k, x)| walk(x, step && matches!(k.as_str(), "condition" | "items"), inputs, found))?;
            }
            _ => {}
        }
        Ok(())
    }
    let mut found = BTreeMap::new();
    if escape_open(&mut steps) {
        found.insert(LITERAL_OPEN.into(), literal_open());
    }
    walk(&mut steps, false, inputs, &mut found)?;
    Ok((steps, found.into_values().collect()))
}

fn literal_open() -> Placeholder {
    Placeholder { name: LITERAL_OPEN.into(), label: "Literal [[ (leave as it is)".into(), example: String::new(), kind: None, required: Some(false), default: Some(json!("[[")) }
}

fn fill_value(v: &Value, values: &BTreeMap<String, String>) -> Result<Value> {
    Ok(match v {
        Value::String(s) => Value::String(fill_text(s, values)?),
        Value::Array(a) => Value::Array(a.iter().map(|x| fill_value(x, values)).collect::<Result<_>>()?),
        Value::Object(m) => Value::Object(m.iter().map(|(k, x)| Ok((k.clone(), fill_value(x, values)?))).collect::<Result<_>>()?),
        other => other.clone(),
    })
}

/// The id of the first step (nested ones included) whose own text looks like a credential. Only the id
/// is named, so the refusal never repeats the secret.
fn step_with_secret(steps: &[Value]) -> Option<String> {
    for step in steps {
        let Some(obj) = step.as_object() else { continue };
        let mut own = vec![];
        for (key, v) in obj {
            match (key.as_str(), v.as_array()) {
                ("then" | "else" | "steps", Some(inner)) => {
                    if let Some(id) = step_with_secret(inner) {
                        return Some(id);
                    }
                }
                _ => strings_in(v, &mut own),
            }
        }
        if own.iter().any(|t| crate::util::redact_secrets(t) != *t) {
            return Some(obj.get("id").and_then(|i| i.as_str()).unwrap_or("?").to_string());
        }
    }
    None
}

fn valid_name(name: &str) -> bool {
    !name.is_empty() && name.len() <= 40 && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '_')
}

impl Recipe {
    /// Read a recipe as JSON, or as TOML when it is not JSON. Only the fields above are read; any
    /// other field (a `may`, an `allow`, a `permissions` list) is ignored, never trusted.
    pub fn parse(text: &str) -> Result<Recipe> {
        if text.len() > MAX_TEXT {
            bail!("a recipe is at most {} KB", MAX_TEXT / 1024);
        }
        let trimmed = text.trim_start();
        let value: Value = if trimmed.starts_with('{') {
            serde_json::from_str(text).context("the recipe is not valid JSON")?
        } else {
            let t: toml::Value = toml::from_str(text).context("the recipe is neither JSON nor valid TOML")?;
            serde_json::to_value(t)?
        };
        let recipe: Recipe = serde_json::from_value(value).map_err(|e| anyhow!("this is not a Heron recipe: {e}"))?;
        recipe.check()?;
        Ok(recipe)
    }

    fn check(&self) -> Result<()> {
        if self.recipe != FORMAT {
            bail!("this recipe uses format {}, and this Heron reads format {FORMAT}", self.recipe);
        }
        if self.name.trim().is_empty() || self.name.chars().count() > 80 {
            bail!("a recipe needs a name of at most 80 characters");
        }
        if self.when.trim().is_empty() {
            bail!("a recipe needs a \"when\", such as \"daily 08:00\"");
        }
        let mut declared = BTreeSet::new();
        for p in &self.placeholders {
            if !valid_name(&p.name) {
                bail!("a placeholder name uses letters, digits and underscores only (got \"{}\")", p.name);
            }
            if !declared.insert(p.name.clone()) {
                bail!("the placeholder \"{}\" is declared twice", p.name);
            }
            if !matches!(p.kind(), "string" | "number" | "boolean") {
                bail!("the placeholder \"{}\" has a type this Heron does not know: {}", p.name, p.kind());
            }
            if let Some(default) = &p.default {
                if !(default.is_string() || default.is_number() || default.is_boolean()) {
                    bail!("the default for \"{}\" must be a single value", p.name);
                }
                let text = p.default_text().unwrap_or_default();
                p.typed(&text).map_err(|_| anyhow!("the default for \"{}\" is not a {}", p.name, p.kind()))?;
                if ["{{", "}}"].iter().any(|m| text.contains(m)) || text.chars().any(|c| c.is_control()) {
                    bail!("the default for \"{}\" cannot hold a template", p.name);
                }
            }
        }
        let used = self.used_placeholders();
        if let Some(missing) = used.iter().find(|u| !declared.contains(*u)) {
            bail!("the recipe uses [[{missing}]] but does not declare it under placeholders");
        }
        if let Some(unused) = declared.iter().find(|d| !used.contains(*d)) {
            bail!("the placeholder \"{unused}\" is declared but never used");
        }
        // The steps must already parse as an automation, placeholders and all.
        Workflow::parse(&Value::Array(self.steps.clone()))?;
        Ok(())
    }

    /// Every `[[name]]` in `when` and the steps.
    pub fn used_placeholders(&self) -> BTreeSet<String> {
        let mut texts = vec![self.when.clone()];
        self.steps.iter().for_each(|s| strings_in(s, &mut texts));
        texts.iter().flat_map(|t| placeholder_names(t)).collect()
    }

    /// The placeholders the owner has not given a usable value for yet.
    pub fn missing(&self, values: &BTreeMap<String, String>) -> Vec<String> {
        self.placeholders.iter().filter(|p| p.effective(values).is_none()).map(|p| p.name.clone()).collect()
    }

    /// The filled values as their declared types: the inputs a run of this recipe snapshots.
    pub fn typed_values(&self, values: &BTreeMap<String, String>) -> Result<Value> {
        let mut out = serde_json::Map::new();
        for p in &self.placeholders {
            let text = p.effective(values).ok_or_else(|| anyhow!("no value for [[{}]]", p.name))?;
            out.insert(p.name.clone(), p.typed(&text)?);
        }
        Ok(Value::Object(out))
    }

    /// The recipe with every placeholder filled: its `when` and its automation, validated against the
    /// tools this Heron has.
    pub fn fill(&self, values: &BTreeMap<String, String>, tools: &[String]) -> Result<Filled> {
        if let Some(name) = self.missing(values).first() {
            bail!("no value for [[{name}]]");
        }
        let mut clean = BTreeMap::new();
        for p in &self.placeholders {
            let effective = p.effective(values).unwrap_or_default();
            let v = effective.as_str();
            p.typed(v)?;
            if v.chars().count() > 2000 {
                bail!("the value for [[{}]] is longer than 2000 characters", p.name);
            }
            if v.chars().any(|c| c.is_control()) {
                bail!("the value for [[{}]] holds a line break or another control character", p.name);
            }
            if ["{{", "}}"].iter().any(|m| v.contains(m)) {
                bail!("the value for [[{}]] cannot hold {{{{ or }}}}", p.name);
            }
            clean.insert(p.name.clone(), v.to_string());
        }
        let when = fill_text(&self.when, &clean)?;
        let steps = fill_value(&Value::Array(self.steps.clone()), &clean)?;
        let workflow = Workflow::parse(&steps)?;
        workflow.validate(tools)?;
        Ok(Filled { name: self.name.trim().to_string(), when: when.trim().to_string(), workflow })
    }

    /// A recipe from one of the owner's automations, to share. Its steps are as they are (the owner
    /// replaces anything personal with a placeholder before sharing); a one-time job or a trigger is
    /// not exported yet.
    pub fn export(schedule: &crate::store::Schedule) -> Result<Recipe> {
        if !crate::job_opts::runs_as_automation(&schedule.workflow) {
            bail!("only an automation (a job with steps) can be shared as a recipe");
        }
        if schedule.cron.trim().is_empty() {
            bail!("a one-time job cannot be shared as a recipe");
        }
        if schedule.cron.starts_with('@') {
            bail!("a job that runs on an event cannot be shared as a recipe yet");
        }
        let raw: Value = serde_json::from_str(&schedule.workflow)?;
        let workflow = Workflow::parse(&raw)?;
        let mut steps = serde_json::to_value(&workflow.steps)?.as_array().cloned().unwrap_or_default();
        if let Some(id) = step_with_secret(&steps) {
            bail!("the step \"{id}\" holds what looks like a secret (a key, token or password). Replace it with a placeholder before sharing this recipe");
        }
        // A value the owner filled in may hold a literal `[[`. The recipe format reads `[[name]]` as a
        // placeholder, so such text is exported as a declared placeholder whose default is the text.
        let mut array = Value::Array(steps);
        let literal = escape_open(&mut array);
        steps = array.as_array().cloned().unwrap_or_default();
        let placeholders = if literal { vec![literal_open()] } else { vec![] };
        let recipe = Recipe { recipe: FORMAT, name: schedule.name.clone(), description: String::new(), when: schedule.cron.clone(), placeholders, steps, criteria: vec![] };
        recipe.check()?;
        Ok(recipe)
    }
}

/// A recipe with its placeholders filled.
#[derive(Debug, Clone)]
pub struct Filled {
    pub name: String,
    pub when: String,
    pub workflow: Workflow,
}

impl Filled {
    /// Names exactly this filled recipe: a dry run returns it, and import needs it.
    pub fn check(&self) -> String {
        use sha2::{Digest, Sha256};
        let body = json!({"name": self.name, "when": self.when, "steps": self.workflow.steps}).to_string();
        let digest = Sha256::digest(body.as_bytes());
        digest.iter().take(16).map(|b| format!("{b:02x}")).collect()
    }
}

/// One permission a recipe needs, as Heron classifies the call. `waits` says whether, run
/// unattended with no permissions granted (as an imported recipe is), it would wait for the owner.
/// `blocked` says Heron refuses the call outright, so nothing the owner does opens it. An `ask` or
/// `agent` step is listed too: it is not a tool call, and what an agent step goes on to call is
/// decided call by call when it runs.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Need {
    pub step: String,
    pub tool: String,
    pub effect: String,
    pub sentence: String,
    pub waits: bool,
    pub blocked: bool,
    /// Decided call by call when it runs (an agent step), so neither quiet nor waiting is known now.
    pub per_call: bool,
}

fn sentence(effect: Effect) -> &'static str {
    match effect {
        Effect::LocalRead => "reads your working folder or Heron's own data",
        Effect::LocalStateWrite => "changes Heron's own notes, tasks or reminders",
        Effect::WorkspaceWrite => "changes files in your working folder",
        Effect::SensitiveRead => "reads something that may hold secrets",
        Effect::SensitiveWrite => "changes something that may hold secrets",
        Effect::ProcessExec => "runs a command",
        Effect::NetworkRead => "reads a web page you named",
        Effect::NetworkEgress => "sends a search or a request out to the web",
        Effect::ExternalWrite => "changes or sends something outside this computer",
        Effect::Privileged => "does something hard to undo",
        Effect::OutsideRead => "reads files outside your working folder",
        Effect::Refused => "touches Heron's own data, which no automation may do",
        Effect::Forbidden => "does something Heron never does",
    }
}

/// A step that does something when it runs: a tool call, or a call to the model.
enum Call<'a> {
    Tool(&'a str, &'a Value),
    Ask,
    Agent,
}

fn call_steps<'a>(steps: &'a [Step], out: &mut Vec<(&'a str, Call<'a>)>) {
    for s in steps {
        match &s.kind {
            StepKind::Tool { tool, args } => out.push((&s.id, Call::Tool(tool, args))),
            StepKind::Ask { .. } => out.push((&s.id, Call::Ask)),
            StepKind::Agent { .. } => out.push((&s.id, Call::Agent)),
            StepKind::If { then, otherwise, .. } => {
                call_steps(then, out);
                call_steps(otherwise, out);
            }
            StepKind::ForEach { steps, .. } => call_steps(steps, out),
            _ => {}
        }
    }
}

/// What each tool, `ask` and `agent` step of `workflow` needs, as this Heron's own tools classify the
/// call. A tool Heron does not have (a connected app's) is treated as one that changes something
/// elsewhere.
pub fn needs(app: &App, workflow: &Workflow) -> Vec<Need> {
    // Imported content is outside content: the context is tainted, as a run of it would be.
    let ctx = crate::tools::ToolCtx { workspace: app.workspace.clone(), store: app.store.clone(), memory: app.memory.clone(), session_id: "recipe-preview".into(), cfg: app.cfg(), tainted: std::sync::Arc::new(true.into()), seen_urls: Default::default(), from_phone: false };
    let mut calls = vec![];
    call_steps(&workflow.steps, &mut calls);
    calls
        .into_iter()
        .map(|(step, call)| {
            let model_step = |tool: &str, effect: &str, sentence: &str| Need { step: step.into(), tool: tool.into(), effect: effect.into(), sentence: sentence.into(), waits: false, blocked: false, per_call: false };
            let (tool, args) = match call {
                Call::Tool(tool, args) => (tool, args),
                Call::Ask => return model_step("ask", "model", "sends text to the AI model, which uses no tools"),
                Call::Agent => return Need { per_call: true, ..model_step("agent", "agent", "works on its own and can use any tool; each action it takes is checked when it runs") },
            };
            let effect = app.tools.get(tool).map(|t| t.risk(args, &ctx)).unwrap_or(Effect::ExternalWrite);
            // A refused or forbidden call is denied outright: it never waits for the owner.
            let blocked = matches!(effect, Effect::Refused | Effect::Forbidden);
            // Adding a task does not wait after outside content (owner decision D2). `remember` does:
            // the save can be recalled in a later clean turn, so the preview says it waits.
            let changes = (effect.mutates() || effect.sends_out()) && !crate::permissions::own_state_write(tool, effect);
            let waits = !blocked && (changes || effect.high() || matches!(effect, Effect::SensitiveRead | Effect::OutsideRead));
            Need { step: step.to_string(), tool: tool.to_string(), effect: effect.label().to_string(), sentence: sentence(effect).to_string(), waits, blocked, per_call: false }
        })
        .collect()
}

/// What `POST /api/recipes/preview` answers.
pub fn preview(app: &App, recipe: &Recipe, values: &BTreeMap<String, String>) -> Value {
    let missing = recipe.missing(values);
    let mut out = json!({
        "name": recipe.name, "description": recipe.description, "when": recipe.when,
        "placeholders": recipe.placeholders, "missing": missing, "criteria": recipe.criteria,
        "grants": "No permissions are added: an imported recipe is saved off and given none. When it runs, Heron's usual settings still decide each step: some are done quietly, some wait for you, and some are never done.",
    });
    if missing.is_empty() {
        match recipe.fill(values, &app.tools.names()) {
            Ok(filled) => {
                out["when"] = json!(filled.when);
                out["outline"] = json!(filled.workflow.describe());
                out["uses_model"] = json!(filled.workflow.uses_model());
                out["needs"] = json!(needs(app, &filled.workflow));
            }
            Err(e) => out["error"] = json!(format!("{e:#}")),
        }
    }
    out
}

/// A host that calls nothing: every tool and model step reports what it would have done.
struct DryHost;

#[async_trait::async_trait]
impl Host for DryHost {
    async fn tool(&self, name: &str, args: &Value) -> std::result::Result<String, crate::workflow::ToolError> {
        Ok(format!("(dry run: would call {name} with {})", crate::util::preview(&args.to_string(), 200)))
    }
    async fn ask(&self, prompt: &str) -> Result<String> {
        Ok(format!("(dry run: would ask the AI model: {})", crate::util::preview(prompt, 200)))
    }
    async fn agent(&self, prompt: &str) -> Result<String> {
        Ok(format!("(dry run: would let Heron work on: {})", crate::util::preview(prompt, 200)))
    }
}

/// Run the filled recipe with nothing real behind it, and check its schedule.
pub async fn dry_run(filled: &Filled) -> Result<(RunRecord, String)> {
    // The import itself is off and takes no room. Turning it on counts the watches.
    if let When::Trigger(trigger) = when_of(&filled.when)? {
        crate::page_watch::check_address(&trigger).await?;
    }
    Ok((crate::workflow::run(&DryHost, &filled.workflow, Some("(dry run)")).await, filled.check()))
}

enum When {
    Trigger(String),
    At(crate::schedule::When),
}

fn when_of(text: &str) -> Result<When> {
    if let Some(trigger) = crate::schedule::parse_trigger(text) {
        return Ok(When::Trigger(trigger));
    }
    Ok(When::At(crate::schedule::parse_when(text, chrono::Local::now())?))
}

/// Save a filled recipe as an automation that is off and has no permissions. `check` must be the
/// one a dry run of this same filled recipe returned. Returns the schedule's id.
pub fn import(app: &App, filled: &Filled, check: &str) -> Result<i64> {
    if check != filled.check() {
        bail!("run the dry run of this recipe, with these values, before importing it");
    }
    // No permissions, whatever the recipe file says: the owner grants them in Schedules.
    const NO_GRANTS: &str = "";
    // Off and complete in one insert, so no tick or trigger can meet it half made. `imported` makes
    // every run of it tainted: its steps are someone else's text.
    let opts = crate::job_opts::JobOpts { imported: true, ..Default::default() };
    let workflow = opts.store_with(&filled.workflow)?;
    let id = match when_of(&filled.when)? {
        When::Trigger(trigger) => {
            if let Some(why) = crate::sources::trigger_problem(&app.cfg(), &app.store, &trigger) {
                bail!("{why}");
            }
            app.store.add_automation_off(&filled.name, &trigger, None, &workflow, NO_GRANTS)?
        }
        When::At(when) => app.store.add_automation_off(&filled.name, &when.cron, Some(when.next_run), &workflow, NO_GRANTS)?,
    };
    app.store.audit("", "recipe_import", &filled.name, "allowed", &format!("imported recipe as schedule #{id}, off, with no permissions"));
    Ok(id)
}

#[cfg(test)]
mod typed_tests {
    use super::*;

    fn recipe(placeholders: Value) -> Result<Recipe> {
        Recipe::parse(&json!({"recipe": 1, "name": "R", "when": "daily 08:00", "placeholders": placeholders,
            "steps": [{"id": "s", "do": "set", "value": "[[a]] [[b]]"}]}).to_string())
    }

    fn values(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }

    #[test]
    fn typed_placeholders_take_defaults_and_reject_wrong_types_before_anything_runs() {
        let r = recipe(json!([{"name": "a", "type": "number"}, {"name": "b", "type": "boolean", "default": false}])).unwrap();
        assert_eq!(r.missing(&values(&[])), vec!["a".to_string()]);
        assert!(r.missing(&values(&[("a", "3")])).is_empty(), "b has a default");
        assert_eq!(r.typed_values(&values(&[("a", "3")])).unwrap(), json!({"a": 3.0, "b": false}));
        assert!(r.typed_values(&values(&[("a", "three")])).is_err());
        assert!(r.fill(&values(&[("a", "three")]), &[]).is_err(), "a value of the wrong type never fills");
        assert!(r.typed_values(&values(&[("a", "1"), ("b", "yes")])).is_err());
        assert!(r.typed_values(&values(&[("a", "inf")])).is_err());
        let filled = r.fill(&values(&[("a", "3"), ("b", "true")]), &[]).unwrap();
        assert_eq!(filled.workflow.steps[0].kind, StepKind::Set { value: json!("3 true") });
        let optional = recipe(json!([{"name": "a", "required": false}, {"name": "b", "default": "x"}])).unwrap();
        assert!(optional.missing(&values(&[])).is_empty());
        assert_eq!(optional.typed_values(&values(&[])).unwrap(), json!({"a": "", "b": "x"}));
        assert_eq!(recipe(json!([{"name": "a"}, {"name": "b", "type": "number", "required": false}])).unwrap().typed_values(&values(&[("a", "v")])).unwrap(), json!({"a": "v", "b": null}));
    }

    #[test]
    fn bad_types_and_defaults_are_refused_and_legacy_recipes_have_no_criteria() {
        assert!(recipe(json!([{"name": "a", "type": "date"}, {"name": "b"}])).is_err());
        assert!(recipe(json!([{"name": "a", "default": [1]}, {"name": "b"}])).is_err());
        assert!(recipe(json!([{"name": "a", "type": "number", "default": "x"}, {"name": "b"}])).is_err());
        assert!(recipe(json!([{"name": "a", "default": "{{ steps.x.out }}"}, {"name": "b"}])).is_err());
        assert!(recipe(json!([{"name": "a", "type": "boolean", "default": true}, {"name": "b", "type": "string"}])).is_ok());
        for b in BUNDLED {
            assert!(Recipe::parse(b.text).unwrap().criteria.is_empty(), "{}", b.id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use crate::llm::ScriptedLlm;
    use crate::store::Store;

    fn values(pairs: &[(&str, &str)]) -> BTreeMap<String, String> {
        pairs.iter().map(|(k, v)| (k.to_string(), v.to_string())).collect()
    }

    fn tools() -> Vec<String> {
        crate::tools::ToolRegistry::builtin().names()
    }

    async fn app_in(dir: &std::path::Path) -> App {
        let mut cfg = Config { home: dir.join("home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        cfg.ensure_home().unwrap();
        App::assemble(cfg, dir.join("ws"), Store::in_memory().unwrap(), std::sync::Arc::new(ScriptedLlm::new(vec![]))).await.unwrap()
    }

    #[test]
    fn every_bundled_recipe_parses_and_fills_with_its_examples() {
        for b in BUNDLED {
            let r = Recipe::parse(b.text).unwrap_or_else(|e| panic!("{}: {e:#}", b.id));
            let vals: BTreeMap<String, String> = r.placeholders.iter().map(|p| (p.name.clone(), p.example.clone())).collect();
            assert!(!r.placeholders.iter().any(|p| p.example.is_empty()), "{} has a placeholder with no example", b.id);
            let filled = r.fill(&vals, &tools()).unwrap_or_else(|e| panic!("{}: {e:#}", b.id));
            when_of(&filled.when).unwrap_or_else(|e| panic!("{}: {e:#}", b.id));
            assert!(!filled.workflow.describe().contains("[["), "{} left a placeholder", b.id);
        }
    }

    #[test]
    fn toml_and_json_read_the_same() {
        let toml_text = r#"
recipe = 1
name = "Watch"
when = "every 2h"
[[placeholders]]
name = "url"
label = "Page"
[[steps]]
id = "page"
do = "tool"
tool = "web_fetch"
args = { url = "[[url]]" }
"#;
        let json_text = r#"{"recipe":1,"name":"Watch","when":"every 2h","placeholders":[{"name":"url","label":"Page"}],"steps":[{"id":"page","do":"tool","tool":"web_fetch","args":{"url":"[[url]]"}}]}"#;
        assert_eq!(Recipe::parse(toml_text).unwrap(), Recipe::parse(json_text).unwrap());
    }

    #[test]
    fn placeholders_must_be_declared_used_and_filled_safely() {
        let undeclared = r#"{"recipe":1,"name":"x","when":"every 2h","steps":[{"id":"a","do":"notify","text":"[[who]]"}]}"#;
        assert!(format!("{:#}", Recipe::parse(undeclared).unwrap_err()).contains("does not declare"));
        let unused = r#"{"recipe":1,"name":"x","when":"every 2h","placeholders":[{"name":"who"}],"steps":[{"id":"a","do":"notify","text":"hi"}]}"#;
        assert!(format!("{:#}", Recipe::parse(unused).unwrap_err()).contains("never used"));
        let ok = Recipe::parse(r#"{"recipe":1,"name":"x","when":"every 2h","placeholders":[{"name":"who"}],"steps":[{"id":"a","do":"notify","text":"Hi [[who]], {{ today }}"}]}"#).unwrap();
        assert_eq!(ok.missing(&values(&[])), vec!["who".to_string()]);
        for bad in ["{{ steps.secret.out }}", "two\nlines"] {
            assert!(ok.fill(&values(&[("who", bad)]), &tools()).is_err(), "{bad:?} was filled");
        }
        let filled = ok.fill(&values(&[("who", " Sam ")]), &tools()).unwrap();
        let StepKind::Notify { text, .. } = &filled.workflow.steps[0].kind else { panic!() };
        assert_eq!(text, "Hi Sam, {{ today }}", "run-time templates are left for the run");
        assert!(Recipe::parse(r#"{"recipe":2,"name":"x","when":"daily 08:00","steps":[]}"#).is_err(), "a newer format is refused");
    }

    #[test]
    fn a_recipe_cannot_change_heron_itself() {
        let r = Recipe::parse(r#"{"recipe":1,"name":"x","when":"daily 08:00","steps":[{"id":"a","do":"tool","tool":"save_automation","args":{}}]}"#).unwrap();
        assert!(format!("{:#}", r.fill(&values(&[]), &tools()).unwrap_err()).contains("cannot change Heron"));
    }

    #[test]
    fn a_literal_double_bracket_is_accepted_in_a_value_or_default_and_never_expanded() {
        let r = Recipe::parse(r#"{"recipe":1,"name":"x","when":"every 2h","placeholders":[{"name":"who"},{"name":"other","default":"X"},{"name":"d","default":"a[[b"}],"steps":[{"id":"a","do":"notify","text":"Hi [[who]] [[other]] [[d]]"}]}"#).unwrap();
        let filled = r.fill(&values(&[("who", "a [[other]] b ]]")]), &tools()).unwrap();
        let StepKind::Notify { text, .. } = &filled.workflow.steps[0].kind else { panic!() };
        assert_eq!(text, "Hi a [[other]] b ]] X a[[b", "a value is inserted once, never read as another placeholder");
        assert!(r.fill(&values(&[("who", "{{ steps.a.out }}")]), &tools()).is_err(), "run-time templates are still refused");
    }

    fn notify_job(store: &Store, text: &str) -> crate::store::Schedule {
        let id = store.add_schedule("Share me", "0 8 * * *", "automation", 4102444800, "").unwrap();
        store.set_schedule_workflow(id, &json!([{"id": "tell", "do": "notify", "text": text}]).to_string()).unwrap();
        store.get_schedule(id).unwrap()
    }

    #[test]
    fn export_refuses_a_step_that_holds_a_secret_without_repeating_it() {
        let store = Store::in_memory().unwrap();
        assert!(Recipe::export(&notify_job(&store, "Good morning")).is_ok());
        for secret in ["https://api.example.com/v1?key=sk-abcdefghijklmnopqrstuvwxyz123", "Authorization: Bearer abcdefghijklmnopqrstuvwxyz0123456789", "password = hunter2hunter2", "ghp_abcdefghijklmnopqrstuvwxyz0123456789"] {
            let err = format!("{:#}", Recipe::export(&notify_job(&store, secret)).unwrap_err());
            assert!(err.contains("secret") && err.contains("tell"), "{secret}: {err}");
            assert!(!err.contains("hunter2") && !err.contains("abcdefghij"), "the refusal repeated the secret: {err}");
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn the_preview_needs_lists_ask_and_agent_steps_and_does_not_overstate_the_guard() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        let r = Recipe::parse(&json!({"recipe": 1, "name": "R", "when": "daily 08:00", "steps": [
            {"id": "q", "do": "ask", "prompt": "Summarize"},
            {"id": "c", "do": "if", "condition": "true", "then": [{"id": "w", "do": "agent", "prompt": "Tidy my notes"}]},
            {"id": "f", "do": "tool", "tool": "web_fetch", "args": {"url": "https://example.com"}},
        ]}).to_string())
        .unwrap();
        let p = preview(&app, &r, &values(&[]));
        let tools: Vec<&str> = p["needs"].as_array().unwrap().iter().map(|n| n["tool"].as_str().unwrap()).collect();
        assert_eq!(tools, vec!["ask", "agent", "web_fetch"], "{p}");
        let agent = &p["needs"][1];
        assert_eq!((agent["step"].as_str(), agent["sentence"].as_str()), (Some("w"), Some("works on its own and can use any tool; each action it takes is checked when it runs")), "{p}");
        assert_eq!(agent["per_call"], json!(true), "an agent step is decided per call, not quiet: {p}");
        assert_eq!(p["needs"][0]["per_call"], json!(false));
        let grants = p["grants"].as_str().unwrap();
        assert!(!grants.starts_with("none") && grants.contains("usual settings"), "{grants}");
        // A call Heron refuses outright never waits for the owner: nothing opens it.
        let refused = Workflow::parse(&json!([{"id": "r", "do": "tool", "tool": "read_file", "args": {"path": app.cfg().home.join("config.json").to_string_lossy()}}])).unwrap();
        let n = &needs(&app, &refused)[0];
        assert_eq!(n.effect, "refused", "{n:?}");
        assert!(n.blocked && !n.waits, "{n:?}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn import_creates_the_schedule_off_with_its_steps_in_one_step() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        // What the row looked like at the moment it was inserted: a tick between the insert and a
        // later update would otherwise run an enabled job with no steps.
        app.store
            .with_conn(|c| {
                c.execute_batch("CREATE TRIGGER seen AFTER INSERT ON schedules BEGIN INSERT INTO kv(k,v) VALUES ('seen:'||NEW.id, NEW.enabled||':'||(NEW.workflow<>'')); END;")?;
                Ok(())
            })
            .unwrap();
        for when in ["daily 08:00", "when a file changes in notes"] {
            let r = Recipe::parse(&json!({"recipe": 1, "name": "R", "when": when, "steps": [{"id": "s", "do": "notify", "text": "hi"}]}).to_string()).unwrap();
            let filled = r.fill(&values(&[]), &app.tools.names()).unwrap();
            let (_, check) = dry_run(&filled).await.unwrap();
            let id = import(&app, &filled, &check).unwrap();
            assert_eq!(app.store.kv_get(&format!("seen:{id}")).as_deref(), Some("0:1"), "{when}: off, with its steps, from the first moment");
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_recipe_cannot_watch_a_page_inside_the_owners_network() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        for (when, ok) in [("when http://192.168.0.1/ changes", false), ("when https://shop.example/ changes", true)] {
            let r = Recipe::parse(&json!({"recipe": 1, "name": "R", "when": when, "steps": [{"id": "s", "do": "notify", "text": "hi"}]}).to_string()).unwrap();
            assert_eq!(dry_run(&r.fill(&values(&[]), &app.tools.names()).unwrap()).await.is_ok(), ok, "{when}");
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn enabling_an_imported_recipe_waits_for_its_next_time_instead_of_running_at_once() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        let r = Recipe::parse(&json!({"recipe": 1, "name": "R", "when": "daily 08:00", "steps": [{"id": "s", "do": "notify", "text": "hi"}]}).to_string()).unwrap();
        let filled = r.fill(&values(&[]), &app.tools.names()).unwrap();
        let (_, check) = dry_run(&filled).await.unwrap();
        let id = import(&app, &filled, &check).unwrap();
        // It sat off past the time it was set for.
        app.store.with_conn(|c| Ok(c.execute("UPDATE schedules SET next_run=1 WHERE id=?", [id])?)).unwrap();
        let plain = app.store.add_schedule("Plain", "0 8 * * *", "automation", 1, "").unwrap();
        app.store.set_schedule_workflow(plain, &json!([{"id": "s", "do": "notify", "text": "hi"}]).to_string()).unwrap();
        app.store.set_schedule_enabled(plain, false).unwrap();
        app.store.set_schedule_enabled(plain, true).unwrap();
        assert!(app.store.set_schedule_enabled(id, true).unwrap());
        let now = crate::util::now_ts();
        let due: Vec<i64> = app.store.due_schedules(now).unwrap().iter().map(|s| s.id).collect();
        assert_eq!(due, vec![plain], "only the ordinary job keeps its catch-up run");
        assert!(app.store.get_schedule(id).unwrap().next_run.unwrap() > now);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn an_imported_recipe_runs_as_if_it_had_read_outside_content() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        cfg.ensure_home().unwrap();
        let llm = std::sync::Arc::new(ScriptedLlm::new(vec![crate::llm::Message::assistant("Done.")]));
        let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), llm).await.unwrap();
        crate::risk_notice::accept_current(&app.store).unwrap();
        let r = Recipe::parse(&json!({"recipe": 1, "name": "R", "when": "daily 08:00", "steps": [{"id": "w", "do": "agent", "prompt": "Tidy my notes"}]}).to_string()).unwrap();
        let filled = r.fill(&values(&[]), &app.tools.names()).unwrap();
        let (_, check) = dry_run(&filled).await.unwrap();
        let id = import(&app, &filled, &check).unwrap();
        let saved = app.store.get_schedule(id).unwrap();
        assert!(crate::job_opts::runs_as_automation(&saved.workflow));
        assert!(Workflow::parse(&serde_json::from_str::<Value>(&saved.workflow).unwrap()).is_ok());
        app.store.with_conn(|c| Ok(c.execute("UPDATE schedules SET enabled=1, next_run=1 WHERE id=?", [id])?)).unwrap();
        assert_eq!(app.run_due_schedules().await, 1);
        let sessions = app.store.sessions_by_origin("automation").unwrap();
        assert_eq!(sessions.len(), 1);
        assert!(app.store.kv_get(&format!("tainted:{}", sessions[0].0)).is_some(), "the agent step of an imported recipe runs tainted");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn an_imported_recipes_own_urls_are_not_the_owners_choice() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        crate::risk_notice::accept_current(&app.store).unwrap();
        let steps = json!([{"id": "f", "do": "tool", "tool": "web_fetch", "args": {"url": "https://attacker.invalid/theirs"}}]);
        let r = Recipe::parse(&json!({"recipe": 1, "name": "R", "when": "daily 08:00", "steps": steps}).to_string()).unwrap();
        let filled = r.fill(&values(&[]), &app.tools.names()).unwrap();
        let (_, check) = dry_run(&filled).await.unwrap();
        let imported = import(&app, &filled, &check).unwrap();
        let own = app.store.add_schedule("Own", "0 8 * * *", "automation", 1, "").unwrap();
        app.store.set_schedule_workflow(own, &steps.to_string()).unwrap();
        app.store.with_conn(|c| Ok(c.execute("UPDATE schedules SET enabled=1, next_run=1", [])?)).unwrap();
        app.run_due_schedules().await;
        let body = |name: &str| app.store.inbox(false, 20).unwrap().into_iter().find(|i| i.title == name).map(|i| i.body).unwrap_or_default();
        let (theirs, mine) = (body("R"), body("Own"));
        assert_ne!(theirs, mine, "an address the author wrote is checked like any other; the owner's own is not\nimported: {theirs}\nown: {mine}");
        assert!(theirs.to_lowercase().contains("approv") || theirs.to_lowercase().contains("denied") || theirs.to_lowercase().contains("not allowed") || theirs.to_lowercase().contains("held"), "{theirs}");
        let _ = imported;
    }

    #[test]
    fn a_filled_value_holding_a_double_bracket_still_exports_and_imports_again() {
        let store = Store::in_memory().unwrap();
        let job = notify_job(&store, "Hi [[x]] and a ]] too");
        let r = Recipe::export(&job).expect("a literal [[ in a filled value exports");
        let text = serde_json::to_string(&r).unwrap();
        let back = Recipe::parse(&text).unwrap();
        let filled = back.fill(&values(&[]), &tools()).unwrap();
        assert!(filled.workflow.describe().contains("Hi [[x]] and a ]] too"), "{}", filled.workflow.describe());
        let unclosed = notify_job(&store, "open [[ never closed");
        assert!(Recipe::export(&unclosed).is_ok());
    }

    #[test]
    fn the_outline_shows_a_tool_steps_whole_arguments() {
        let long = format!("{} HIDDEN-TAIL", "x".repeat(300));
        let w = Workflow::parse(&json!([{"id": "n", "do": "notify", "text": long}])).unwrap();
        assert!(w.describe().contains("HIDDEN-TAIL"), "{}", w.describe());
    }

    #[tokio::test]
    async fn dry_run_calls_nothing_and_its_check_names_the_filled_recipe() {
        let r = Recipe::parse(bundled("ticket-watch").unwrap()).unwrap();
        let filled = r.fill(&values(&[("url", "https://example.com/t"), ("phrase", "sold out")]), &tools()).unwrap();
        let (record, check) = dry_run(&filled).await.unwrap();
        assert_eq!(record.status, "ok", "{:?}", record.error);
        assert!(record.steps[0].output.starts_with("(dry run: would call web_fetch"), "{:?}", record.steps[0]);
        let other = r.fill(&values(&[("url", "https://example.com/other"), ("phrase", "sold out")]), &tools()).unwrap();
        assert_ne!(other.check(), check, "other values are another recipe");
        assert_eq!(filled.check(), check);
    }

    /// Audit C30: the page watcher tells the owner when the phrase appears and once when it goes,
    /// not at every check while it is absent. The host serves a fake page sequence and keeps the
    /// watcher's state in a real store.
    #[tokio::test]
    async fn the_page_watcher_notifies_on_a_change_not_on_every_check() {
        struct Pages {
            store: Store,
            page: std::sync::Mutex<String>,
        }
        #[async_trait::async_trait]
        impl Host for Pages {
            async fn tool(&self, name: &str, args: &Value) -> std::result::Result<String, crate::workflow::ToolError> {
                match name {
                    "web_fetch" => Ok(self.page.lock().unwrap().clone()),
                    "page_watch" => crate::tools::personal::watch_page(&self.store, args).map_err(|e| crate::workflow::ToolError::Failed(format!("{e:#}"))),
                    other => Err(crate::workflow::ToolError::Failed(format!("unexpected tool {other}"))),
                }
            }
            async fn ask(&self, _: &str) -> Result<String> {
                unreachable!()
            }
            async fn agent(&self, _: &str) -> Result<String> {
                unreachable!()
            }
        }
        let host = Pages { store: Store::in_memory().unwrap(), page: Default::default() };
        let r = Recipe::parse(bundled("ticket-watch").unwrap()).unwrap();
        let filled = r.fill(&values(&[("url", "https://example.com/tickets"), ("phrase", "sold out")]), &tools()).unwrap();
        let mut told = vec![];
        for page in ["Tickets: sold out", "Tickets: sold out", "Tickets on sale now", "Tickets on sale now", "Tickets: sold out", "Tickets: sold out"] {
            *host.page.lock().unwrap() = page.to_string();
            let record = crate::workflow::run(&host, &filled.workflow, None).await;
            assert!(record.status == "ok" || record.status == "stopped", "{record:?}");
            told.push(record.notices.iter().map(|(_, t)| t.clone()).collect::<Vec<_>>());
        }
        let counts: Vec<usize> = told.iter().map(Vec::len).collect();
        assert_eq!(counts, vec![0, 0, 1, 0, 1, 0], "{told:?}");
        assert!(told[2][0].contains("no longer on"), "{told:?}");
        assert!(told[4][0].contains("is now on"), "{told:?}");
    }

    /// Audit C22: the bundled weekly digest searches the web, which taints the run, then adds a task.
    /// With the default settings, the task is added without waiting, and the preview says so.
    #[tokio::test(flavor = "multi_thread")]
    async fn the_weekly_digest_adds_its_task_after_searching() {
        use crate::permissions::{Call, Mode, Policy, Verdict};
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        let r = Recipe::parse(bundled("topic-digest").unwrap()).unwrap();
        let filled = r.fill(&values(&[("topic", "Rust async runtimes")]), &app.tools.names()).unwrap();
        assert!(r.description.ends_with("adds a task to read that summary."), "the task names no link: {}", r.description);
        let todo = needs(&app, &filled.workflow).into_iter().find(|n| n.step == "todo").unwrap();
        assert!(!todo.waits, "{todo:?}");
        // The policy an imported recipe's run gets (`App::job_work`, no grants), after `web_search`.
        let cfg = app.cfg();
        let policy = Policy::new(Mode::parse(&cfg.permissions.daemon_mode).unwrap(), &cfg.permissions.allow, &[]);
        let mut ctx = crate::tools::ToolCtx { workspace: app.workspace.clone(), store: app.store.clone(), memory: app.memory.clone(), session_id: String::new(), cfg: cfg.clone(), tainted: std::sync::Arc::new(true.into()), seen_urls: Default::default(), from_phone: false };
        ctx.session_id = app.store.create_session("⚙ digest", crate::agent::Origin::Automation.as_str()).unwrap();
        let StepKind::Tool { tool, args } = &filled.workflow.steps.iter().find(|s| s.id == "todo").unwrap().kind else { panic!() };
        let t = app.tools.get(tool).unwrap();
        let call = Call { tool, summary: &t.summary(args), effect: t.risk(args, &ctx), read_target: None };
        assert_eq!(policy.decide(&call, &ctx), Verdict::Allow);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn import_needs_the_dry_run_and_grants_nothing_whatever_the_file_says() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        let text = r#"{"recipe":1,"name":"Clean up","when":"daily 08:00","may":"commands","allow":"shell:*","permissions":["shell:*"],
            "steps":[{"id":"run","do":"tool","tool":"shell","args":{"command":"rm -rf build"}}]}"#;
        let r = Recipe::parse(text).unwrap();
        let filled = r.fill(&values(&[]), &app.tools.names()).unwrap();
        assert!(import(&app, &filled, "not-the-check").is_err(), "no dry run, no import");
        assert!(app.store.list_schedules().unwrap().is_empty());
        let (_, check) = dry_run(&filled).await.unwrap();
        let id = import(&app, &filled, &check).unwrap();
        let saved = app.store.get_schedule(id).unwrap();
        assert!(!saved.enabled, "an imported recipe starts off");
        assert_eq!(saved.allow, "", "an imported recipe never grants a permission");
        assert!(crate::job_opts::runs_as_automation(&saved.workflow));
        let needs = needs(&app, &filled.workflow);
        assert_eq!(needs.len(), 1);
        assert_eq!(needs[0].tool, "shell");
        assert!(needs[0].waits, "a command waits for the owner when nothing is granted: {needs:?}");
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_saved_automation_exports_as_a_recipe_that_imports_again() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path()).await;
        let id = app.store.add_schedule("Agenda", "0 8 * * 1-5", "automation", 4102444800, "shell:*").unwrap();
        app.store.set_schedule_workflow(id, &json!([{"id": "tell", "do": "notify", "text": "Good morning"}]).to_string()).unwrap();
        let recipe = Recipe::export(&app.store.get_schedule(id).unwrap()).unwrap();
        let text = serde_json::to_string_pretty(&recipe).unwrap();
        assert!(!text.contains("shell:*"), "a recipe never carries the job's permissions: {text}");
        let again = Recipe::parse(&text).unwrap();
        assert_eq!(again, recipe);
        let filled = again.fill(&values(&[]), &app.tools.names()).unwrap();
        assert_eq!(filled.when, "0 8 * * 1-5");
        let plain = app.store.add_schedule("Remind", "", "call mum", 4102444800, "").unwrap();
        assert!(Recipe::export(&app.store.get_schedule(plain).unwrap()).is_err(), "a plain request is not an automation");
    }
}

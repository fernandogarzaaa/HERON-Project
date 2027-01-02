//! Options on a scheduled job: script-only, an earlier job's output, a model pin, and catch-up.
//!
//! They live in the automation JSON, next to `steps`. An older automation that is only a list of
//! steps keeps today's behaviour: catch-up on, no pin, and the model is allowed.

use crate::workflow::Workflow;
use anyhow::{bail, Result};
use serde_json::Value;

/// How late a run may be and still count as on time when catch-up is off.
pub const CATCH_UP_GRACE_SECS: i64 = 120;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct JobOpts {
    /// No `ask` or `agent` step. Shell steps run only inside the operating-system sandbox.
    pub script_only: bool,
    /// Another schedule whose last result is outside content for this run.
    pub context_from: Option<i64>,
    /// Model name for this job. Empty means the configured model.
    pub model: Option<String>,
    /// When false, a run that is more than [`CATCH_UP_GRACE_SECS`] late is skipped.
    pub catch_up: bool,
    /// Came in as a shared recipe: its steps are someone else's text, so every run is tainted.
    pub imported: bool,
    /// A plain reminder: the job's request is the owner's message, delivered as it is without the model.
    pub remind: bool,
}

impl Default for JobOpts {
    fn default() -> Self {
        Self { script_only: false, context_from: None, model: None, catch_up: true, imported: false, remind: false }
    }
}

impl JobOpts {
    pub fn from_stored(raw: &str) -> Self {
        serde_json::from_str::<Value>(raw).map(|v| Self::from_value(&v)).unwrap_or_default()
    }

    pub fn from_value(v: &Value) -> Self {
        let Some(obj) = v.as_object() else { return Self::default() };
        let model = obj.get("model").and_then(|m| m.as_str()).map(str::trim).filter(|m| !m.is_empty()).map(str::to_string);
        let context_from = obj.get("context_from").and_then(|n| n.as_i64()).filter(|id| *id > 0);
        Self {
            script_only: obj.get("script_only").and_then(|b| b.as_bool()).unwrap_or(false),
            context_from,
            model,
            catch_up: obj.get("catch_up").and_then(|b| b.as_bool()).unwrap_or(true),
            imported: obj.get("imported").and_then(|b| b.as_bool()).unwrap_or(false),
            remind: obj.get("remind").and_then(|b| b.as_bool()).unwrap_or(false),
        }
    }

    pub fn from_args(args: &Value) -> Result<Self> {
        let opts = Self::from_value(args);
        if let Some(model) = opts.model.clone() {
            check_model_pin(&model)?;
        }
        Ok(opts)
    }

    /// A run that became due at `due` and is being seen at `now`.
    pub fn skip_missed(&self, due: Option<i64>, now: i64) -> bool {
        match due {
            Some(due) if !self.catch_up => now.saturating_sub(due) > CATCH_UP_GRACE_SECS,
            _ => false,
        }
    }

    pub fn ensure_script_only(&self, workflow: &Workflow) -> Result<()> {
        if !self.script_only {
            return Ok(());
        }
        if workflow.uses_model() {
            bail!("a script-only job cannot have an ask or agent step");
        }
        Ok(())
    }

    /// JSON to store. A job with only default options stays a list of steps, as before.
    pub fn store_with(&self, workflow: &Workflow) -> Result<String> {
        if self == &Self::default() {
            return Ok(serde_json::to_string(&workflow.steps)?);
        }
        if let Some(model) = &self.model {
            check_model_pin(model)?;
        }
        let mut body = serde_json::json!({ "steps": workflow.steps });
        let obj = body.as_object_mut().unwrap();
        if self.script_only {
            obj.insert("script_only".into(), Value::Bool(true));
        }
        if let Some(id) = self.context_from {
            obj.insert("context_from".into(), Value::from(id));
        }
        if let Some(model) = &self.model {
            obj.insert("model".into(), Value::String(model.clone()));
        }
        if !self.catch_up {
            obj.insert("catch_up".into(), Value::Bool(false));
        }
        if self.imported {
            obj.insert("imported".into(), Value::Bool(true));
        }
        Ok(body.to_string())
    }
}

/// What the `workflow` column holds for a plain reminder. It has no steps, so the job is not an automation.
pub const REMINDER: &str = r#"{"remind":true}"#;

/// The longest request read as a plain reminder by its words.
const REMINDER_CHARS: usize = 200;

/// What to tell the owner when a job's request is only a reminder by its words: "Remind me to call mum"
/// gives "Call mum". None when it may ask for more than being reminded, such as "remind me about today's
/// meetings", which needs somebody to look them up.
pub fn reminder_by_words(request: &str) -> Option<String> {
    let text = request.trim().trim_end_matches(['.', '!']).trim_end();
    if text.chars().count() > REMINDER_CHARS || text.contains(['\n', '\r']) || [". ", "! ", "? ", "; "].iter().any(|end| text.contains(end)) {
        return None;
    }
    let mut words = text.split_whitespace().peekable();
    let mut next = |any: &[&str]| words.next_if(|w| any.iter().any(|a| w.eq_ignore_ascii_case(a))).is_some();
    next(&["please"]);
    if !next(&["remind"]) {
        return None;
    }
    if next(&["the"]) {
        if !next(&["user", "owner"]) {
            return None;
        }
    } else if !next(&["me", "us"]) {
        return None;
    }
    if !next(&["to", "that"]) {
        return None;
    }
    let rest = words.collect::<Vec<_>>().join(" ");
    let first = rest.chars().next()?;
    Some(format!("{}{}", first.to_uppercase(), &rest[first.len_utf8()..]))
}

/// A model name a job may pin. It is not a flag and it is not a command.
pub fn check_model_pin(model: &str) -> Result<()> {
    let model = model.trim();
    if model.is_empty() || model.chars().count() > 80 || model.starts_with('-') || model.chars().any(|c| c.is_control() || c.is_whitespace()) {
        bail!("a job's model is a short name without spaces or a leading dash");
    }
    Ok(())
}

/// The configured model, with this job's pin applied. A CLI job pins `cli_model`. Any other job pins `model`.
pub fn apply_pin(cfg: &crate::config::Config, pin: &str) -> crate::config::Config {
    let mut cfg = cfg.clone();
    if crate::cli_llm::is_cli_provider(cfg.llm.provider.trim()) {
        cfg.llm.cli_model = pin.to_string();
    } else {
        cfg.llm.model = pin.to_string();
    }
    cfg
}

/// True when this stored automation has a step list (or is damaged and should fail as an automation).
pub fn runs_as_automation(raw: &str) -> bool {
    if raw.trim().is_empty() {
        return false;
    }
    match serde_json::from_str::<Value>(raw) {
        Ok(Value::Array(_)) => true,
        Ok(Value::Object(map)) => map.get("steps").and_then(|s| s.as_array()).is_some(),
        Ok(_) => false,
        Err(_) => true,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn steps(v: Value) -> Workflow {
        Workflow::parse(&v).unwrap()
    }

    #[test]
    fn only_a_request_that_just_reminds_is_read_as_a_reminder() {
        for (said, text) in [
            ("remind me to call mum", "Call mum"),
            ("Please remind me to call mum.", "Call mum"),
            ("Remind the user to take the 8:00 pill!", "Take the 8:00 pill"),
            ("remind me that Anna's birthday is today", "Anna's birthday is today"),
            ("Remind me to élever le chat", "Élever le chat"),
        ] {
            assert_eq!(reminder_by_words(said).as_deref(), Some(text), "{said}");
        }
        for said in [
            "", "remind", "remind me", "remind me to", "remind me about today's meetings", "Write the report", "Remind Anna to call mum",
            "Remind me to call mum. Look up the number first.", "Remind me to call mum\nand list my tasks", "the user wants a reminder",
            &format!("remind me to {}", "x".repeat(200)),
        ] {
            assert_eq!(reminder_by_words(said), None, "{said}");
        }
        assert!(JobOpts::from_stored(REMINDER).remind && !runs_as_automation(REMINDER));
    }

    #[test]
    fn an_old_step_list_keeps_catch_up_and_allows_the_model() {
        let opts = JobOpts::from_stored(r#"[{"id":"a","do":"ask","prompt":"hi"}]"#);
        assert_eq!(opts, JobOpts::default());
        assert!(!opts.skip_missed(Some(1_000), 1_000 + CATCH_UP_GRACE_SECS + 5));
    }

    #[test]
    fn catch_up_off_skips_a_late_run_and_keeps_one_that_is_only_slightly_late() {
        let opts = JobOpts::from_value(&json!({"catch_up": false, "steps": []}));
        assert!(!opts.skip_missed(Some(1_000), 1_000 + CATCH_UP_GRACE_SECS));
        assert!(opts.skip_missed(Some(1_000), 1_000 + CATCH_UP_GRACE_SECS + 1));
        assert!(!opts.skip_missed(None, 9_000));
    }

    #[test]
    fn script_only_rejects_a_model_step_and_a_bad_model_pin() {
        let opts = JobOpts { script_only: true, ..JobOpts::default() };
        let ask = steps(json!([{"id": "a", "do": "ask", "prompt": "hi"}]));
        assert!(opts.ensure_script_only(&ask).is_err());
        let tool = steps(json!([{"id": "a", "do": "tool", "tool": "shell", "args": {"command": "echo hi"}}]));
        assert!(opts.ensure_script_only(&tool).is_ok());
        assert!(check_model_pin("claude-haiku").is_ok());
        assert!(check_model_pin("-rf").is_err());
        assert!(check_model_pin("has space").is_err());
        assert!(check_model_pin("bad\nname").is_err());
    }

    #[test]
    fn options_round_trip_without_changing_a_plain_step_list() {
        let plain = steps(json!([{"id": "n", "do": "notify", "text": "hi"}]));
        let stored = JobOpts::default().store_with(&plain).unwrap();
        assert!(stored.starts_with('['));
        let opts = JobOpts { script_only: true, context_from: Some(4), model: Some("haiku".into()), catch_up: false, imported: true, remind: false };
        let stored = opts.store_with(&plain).unwrap();
        let back = JobOpts::from_stored(&stored);
        assert_eq!(back, opts);
        assert!(runs_as_automation(&stored));
        assert!(!runs_as_automation(""));
        assert!(runs_as_automation("{ not json"));
    }
}

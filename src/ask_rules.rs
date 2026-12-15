//! Ask rules (heron-parity.md CUJ P-4 and §2, "Action rules"): globs on `tool:summary` that make a
//! matching call ask every time, in every mode, Yolo included.
//!
//! The matcher itself lives in [`crate::permissions::Policy`] (`ask`, step 4b of `decide`): a never
//! rule still beats an ask rule, an ask rule beats the mode and every allow rule, and the call is once
//! only, so no conversation grant or "always" answer covers it. This module is the owner's way to
//! list, add and remove them at run time. Each change is written to `config.toml`'s
//! `permissions.ask` through [`App::update_config`] (which merges a list field, so another Heron's
//! change to it is kept) and then made live on the app's policy, which every background policy (jobs,
//! proactive work, channel turns) copies its ask rules from when it is built.

use crate::app::{App, ConfigChange};
use anyhow::{bail, Result};
use serde::Serialize;

/// One ask rule as `GET /api/ask-rules` lists it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct AskRule {
    /// The glob, exactly as written, such as `shell:*git push*`.
    pub rule: String,
    /// The tool it names: the part before the first `:` (`*` for a bare `*`).
    pub tool: String,
    /// Whether `config.toml` lists it. A rule added only in memory (a test, an override) is still in force.
    pub in_file: bool,
}

/// Why a rule cannot be an ask rule, as the API's `message`.
pub fn check_rule(rule: &str) -> Result<()> {
    if rule.is_empty() {
        bail!("an ask rule cannot be empty");
    }
    if rule != rule.trim() {
        bail!("an ask rule cannot start or end with a space");
    }
    if rule.chars().count() > 500 {
        bail!("an ask rule is at most 500 characters");
    }
    if rule.chars().any(char::is_control) {
        bail!("an ask rule cannot hold a line break or another control character");
    }
    // A `read:` folder grant is matched by path, never as a glob, so as an ask rule it would never match.
    if rule.starts_with("read:") || rule.starts_with("read=:") {
        bail!("a read: folder rule is a grant, not a glob; ask on a tool instead, such as read_file:*secret*");
    }
    if rule != "*" && !rule.contains(':') {
        bail!("an ask rule is tool:pattern, such as shell:*git push*");
    }
    globset::Glob::new(rule).map_err(|e| anyhow::anyhow!("'{rule}' is not a valid glob: {e}"))?;
    Ok(())
}

fn tool_of(rule: &str) -> String {
    rule.split_once(':').map_or(rule, |(tool, _)| tool).to_string()
}

impl App {
    /// Every ask rule in force on the app's policy, in the order they were added, each saying whether
    /// `config.toml` lists it.
    pub fn ask_rules_now(&self) -> Vec<AskRule> {
        let in_file = self.cfg().permissions.ask.clone();
        self.policy.ask_rules().into_iter().map(|rule| AskRule { tool: tool_of(&rule), in_file: in_file.contains(&rule), rule }).collect()
    }

    /// Add an ask rule: saved in `config.toml`, then live for the next call, in every run. A rule
    /// already there is not added twice. A rule [`check_rule`] refuses changes nothing.
    pub fn add_ask_rule(&self, rule: &str) -> Result<()> {
        check_rule(rule)?;
        let saved = rule.to_string();
        self.update_config(ConfigChange::edit(move |c| {
            if !c.permissions.ask.contains(&saved) {
                c.permissions.ask.push(saved);
            }
        }))?;
        self.policy.add_ask(rule)
    }

    /// Remove an ask rule, exactly as written, from `config.toml` and the live policy. False when it
    /// is not an ask rule. A never rule is never touched here.
    pub fn remove_ask_rule(&self, rule: &str) -> Result<bool> {
        let live = self.policy.ask_rules().iter().any(|r| r == rule);
        let filed = self.cfg().permissions.ask.iter().any(|r| r == rule);
        if !live && !filed {
            return Ok(false);
        }
        if filed {
            let gone = rule.to_string();
            self.update_config(ConfigChange::edit(move |c| c.permissions.ask.retain(|r| *r != gone)))?;
        }
        self.policy.remove_ask(rule);
        Ok(true)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::config::Config;
    use crate::llm::ScriptedLlm;
    use crate::permissions::{test_ctx, Call, Effect, Mode, Verdict};
    use crate::store::Store;
    use std::sync::Arc;

    async fn app_in(dir: &std::path::Path, tweak: impl FnOnce(&mut Config)) -> App {
        let mut cfg = Config { home: dir.join("home"), ..Default::default() };
        cfg.agent.auto_memory = false;
        tweak(&mut cfg);
        cfg.ensure_home().unwrap();
        App::assemble(cfg, dir.join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap()
    }

    fn decide(app: &App, summary: &str) -> Verdict {
        let call = Call { tool: "shell", summary, effect: Effect::ProcessExec, read_target: None };
        app.policy.decide(&call, &test_ctx(false))
    }

    #[test]
    fn a_bad_rule_is_refused_with_a_reason() {
        for bad in ["", " shell:*", "shell:[push", "gitpush", "read:/Users/sam", "read=:/etc/hosts", "shell:a\nb"] {
            assert!(check_rule(bad).is_err(), "{bad:?} was accepted");
        }
        for good in ["shell:*git push*", "web_fetch:*competitor.com*", "mcp__*:*", "*"] {
            assert!(check_rule(good).is_ok(), "{good:?} was refused");
        }
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn ask_rule_added_at_run_time_beats_yolo_and_an_allow_rule_and_is_saved() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path(), |c| {
            c.permissions.mode = "yolo".into();
            c.permissions.allow = vec!["shell:git *".into()];
        })
        .await;
        app.policy.set_mode(Mode::Yolo);
        assert_eq!(decide(&app, "git push origin main"), Verdict::Allow, "before the rule");

        app.add_ask_rule("shell:*git push*").unwrap();
        app.add_ask_rule("shell:*git push*").unwrap();
        assert_eq!(decide(&app, "git push origin main"), Verdict::Ask, "the ask rule beats yolo and the allow rule");
        assert_eq!(decide(&app, "git push && rm -rf build"), Verdict::Ask, "a chained command matches too");
        assert_eq!(decide(&app, "git status"), Verdict::Allow, "a command the rule does not name");
        assert!(app.policy.once_only("shell", "git push origin main"), "no conversation grant covers it");
        assert_eq!(app.ask_rules_now(), vec![AskRule { rule: "shell:*git push*".into(), tool: "shell".into(), in_file: true }]);

        let on_disk = Config::read_saved(&app.cfg().home).unwrap();
        assert_eq!(on_disk.permissions.ask, vec!["shell:*git push*".to_string()], "saved once in config.toml");

        assert!(app.remove_ask_rule("shell:*git push*").unwrap());
        assert!(!app.remove_ask_rule("shell:*git push*").unwrap(), "already gone");
        assert_eq!(decide(&app, "git push origin main"), Verdict::Allow);
        assert!(Config::read_saved(&app.cfg().home).unwrap().permissions.ask.is_empty());
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_never_rule_still_beats_an_ask_rule_and_removing_an_ask_never_lifts_a_never() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path(), |c| c.permissions.deny = vec!["shell:*git push*".into()]).await;
        app.add_ask_rule("shell:*git push*").unwrap();
        assert!(matches!(decide(&app, "git push"), Verdict::Deny(_)));
        assert!(app.remove_ask_rule("shell:*git push*").unwrap());
        assert!(matches!(decide(&app, "git push"), Verdict::Deny(_)), "the never rule is untouched");
        assert!(app.policy.deny_rules().contains(&"shell:*git push*".to_string()));
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn ask_rules_from_config_are_listed_and_survive_a_restart() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path(), |_| {}).await;
        app.add_ask_rule("web_fetch:*competitor.com*").unwrap();
        let home = app.cfg().home.clone();
        drop(app);
        let cfg = Config::read_saved(&home).unwrap();
        let again = App::assemble(Config { home: home.clone(), ..cfg }, dir.path().join("ws"), Store::in_memory().unwrap(), Arc::new(ScriptedLlm::new(vec![]))).await.unwrap();
        assert_eq!(again.ask_rules_now(), vec![AskRule { rule: "web_fetch:*competitor.com*".into(), tool: "web_fetch".into(), in_file: true }]);
    }

    #[tokio::test(flavor = "multi_thread")]
    async fn a_refused_rule_changes_nothing() {
        let dir = tempfile::tempdir().unwrap();
        let app = app_in(dir.path(), |_| {}).await;
        assert!(app.add_ask_rule("shell:[push").is_err());
        assert!(app.ask_rules_now().is_empty());
        assert!(Config::read_saved(&app.cfg().home).unwrap().permissions.ask.is_empty());
    }
}

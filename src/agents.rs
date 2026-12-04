//! Named agents: a saved identity with its own instructions, a permission ceiling, and
//! rules that can only be "never" or "ask". An agent's rule cannot allow something.
//! The default agent, `heron`, is not stored here and cannot be removed.

use crate::permissions::{Mode, Policy};
use crate::store::Store;
use anyhow::{bail, Result};
use globset::Glob;
use serde::{Deserialize, Serialize};

const KEY: &str = "named_agents";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct AgentRule {
    pub pattern: String,
    pub verdict: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct NamedAgent {
    pub id: String,
    pub name: String,
    pub call_names: Vec<String>,
    pub instructions: String,
    pub mode_ceiling: String,
    pub rules: Vec<AgentRule>,
}

/// The stricter of the desktop mode and an agent's ceiling. A named agent cannot
/// be looser than the mode the owner set for the desktop.
pub fn effective_mode(desktop: &str, ceiling: &str) -> Result<Mode> {
    let desktop = Mode::parse(desktop)?;
    let ceiling = Mode::parse(ceiling)?;
    Ok(if rank(ceiling) < rank(desktop) { ceiling } else { desktop })
}

fn rank(mode: Mode) -> u8 {
    match mode {
        Mode::ReadOnly => 0,
        Mode::Ask => 1,
        Mode::Auto => 2,
        Mode::Yolo => 3,
    }
}

pub fn validate(agent: &NamedAgent) -> Result<()> {
    if agent.id == "heron" {
        bail!("heron is the default agent");
    }
    if agent.id.is_empty() || agent.id.len() > 40 || !agent.id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
        bail!("bad_agent id");
    }
    let name = agent.name.trim();
    if name.is_empty() || name.len() > 80 || name.chars().any(|c| c.is_control()) {
        bail!("bad_agent name");
    }
    if agent.call_names.len() > 8 {
        bail!("bad_agent call_names");
    }
    for call in &agent.call_names {
        let call = call.trim();
        if call.is_empty() || call.len() > 40 || call.chars().any(|c| c.is_control()) {
            bail!("bad_agent call_names");
        }
    }
    if agent.instructions.len() > 8_000 {
        bail!("bad_agent instructions");
    }
    if Mode::parse(&agent.mode_ceiling).is_err() {
        bail!("bad_agent mode_ceiling");
    }
    let mut seen = Vec::new();
    for rule in &agent.rules {
        if rule.verdict != "never" && rule.verdict != "ask" {
            bail!("an agent's rule can only be never or ask");
        }
        if rule.pattern.is_empty() || Glob::new(&rule.pattern).is_err() {
            bail!("bad_agent rule");
        }
        if seen.contains(&rule.pattern) {
            bail!("bad_agent rule");
        }
        seen.push(rule.pattern.clone());
    }
    Ok(())
}

fn load(store: &Store) -> Result<Vec<NamedAgent>> {
    match store.kv_get(KEY) {
        None => Ok(vec![]),
        Some(raw) => serde_json::from_str(&raw).map_err(|e| anyhow::anyhow!("named agents could not be read: {e}")),
    }
}

fn store_all(store: &Store, agents: &[NamedAgent]) -> Result<()> {
    store.kv_set(KEY, &serde_json::to_string(agents)?)
}

pub fn list(store: &Store) -> Result<Vec<NamedAgent>> {
    load(store)
}

/// Insert or replace one agent. A second agent with the same name is refused.
pub fn save(store: &Store, agent: &NamedAgent) -> Result<()> {
    validate(agent)?;
    let mut agents = load(store)?;
    if agents.iter().any(|a| a.id != agent.id && a.name.trim().eq_ignore_ascii_case(agent.name.trim())) {
        bail!("name_taken");
    }
    if let Some(existing) = agents.iter_mut().find(|a| a.id == agent.id) {
        *existing = agent.clone();
    } else {
        agents.push(agent.clone());
    }
    store_all(store, &agents)
}

/// Remove one agent. False when it was not saved. The default agent cannot be removed.
pub fn remove(store: &Store, id: &str) -> Result<bool> {
    if id == "heron" {
        bail!("heron is the default agent");
    }
    let mut agents = load(store)?;
    let before = agents.len();
    agents.retain(|a| a.id != id);
    if agents.len() == before {
        return Ok(false);
    }
    store_all(store, &agents)?;
    Ok(true)
}

/// Apply an agent's never and ask rules onto a policy. Allow rules are not a thing an agent has.
pub fn apply_rules(policy: &Policy, agent: &NamedAgent) -> Result<()> {
    validate(agent)?;
    for rule in &agent.rules {
        match rule.verdict.as_str() {
            "never" => policy.add_deny(&rule.pattern)?,
            "ask" => policy.add_ask(&rule.pattern)?,
            _ => bail!("an agent's rule can only be never or ask"),
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{decide_for, Effect, Verdict};

    fn mango() -> NamedAgent {
        NamedAgent {
            id: "mango".into(),
            name: "Mango".into(),
            call_names: vec!["Mango".into()],
            instructions: "You keep the garden notes.".into(),
            mode_ceiling: "ask".into(),
            rules: vec![AgentRule { pattern: "shell:*git push*".into(), verdict: "ask".into() }],
        }
    }

    #[test]
    fn an_agent_rule_cannot_allow_and_heron_cannot_be_removed() {
        let mut agent = mango();
        agent.rules.push(AgentRule { pattern: "shell:*".into(), verdict: "allow".into() });
        assert!(validate(&agent).unwrap_err().to_string().contains("never or ask"));
        let store = Store::in_memory().unwrap();
        assert!(remove(&store, "heron").unwrap_err().to_string().contains("default agent"));
        assert!(!remove(&store, "mango").unwrap());
    }

    #[test]
    fn a_saved_agent_roundtrips_and_names_are_unique() {
        let store = Store::in_memory().unwrap();
        save(&store, &mango()).unwrap();
        assert_eq!(list(&store).unwrap(), vec![mango()]);
        let mut other = mango();
        other.id = "mango-2".into();
        assert!(save(&store, &other).unwrap_err().to_string().contains("name_taken"));
        assert!(remove(&store, "mango").unwrap());
        assert!(list(&store).unwrap().is_empty());
    }

    #[test]
    fn the_ceiling_cannot_be_looser_than_the_desktop_mode() {
        assert_eq!(effective_mode("yolo", "ask").unwrap(), Mode::Ask);
        assert_eq!(effective_mode("readonly", "yolo").unwrap(), Mode::ReadOnly);
        assert_eq!(effective_mode("auto", "auto").unwrap(), Mode::Auto);
    }

    #[test]
    fn an_agents_ask_rule_asks_in_yolo_and_its_never_rule_still_wins() {
        let mut agent = mango();
        agent.rules.push(AgentRule { pattern: "shell:*sudo*".into(), verdict: "never".into() });
        let policy = Policy::new(Mode::Yolo, &["shell:*".into()], &[]);
        apply_rules(&policy, &agent).unwrap();
        assert_eq!(decide_for(&policy, "shell", "git push origin main", Effect::ProcessExec, false), Verdict::Ask);
        assert!(matches!(decide_for(&policy, "shell", "sudo reboot", Effect::ProcessExec, false), Verdict::Deny(_)));
    }
}

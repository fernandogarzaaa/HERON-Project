//! Skill outcome scorecards: uses, done-check pass/fail, and undo counts.

use super::persist::{self, ScoreField};
use crate::done_check::Outcome;
use crate::store::Store;
use anyhow::Result;

const USED: &str = "skill_used:";

/// A skill was read in this conversation.
pub fn note_use(store: &Store, session_id: &str, skill: &str) -> Result<()> {
    let name = skill.trim();
    if name.is_empty() {
        return Ok(());
    }
    persist::bump_scorecard(store, name, ScoreField::Uses)?;
    let key = format!("{USED}{session_id}");
    let mut names: Vec<String> = store.kv_get(&key).and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default();
    if !names.iter().any(|held| held.eq_ignore_ascii_case(name)) {
        names.push(name.to_string());
        store.kv_set(&key, &serde_json::to_string(&names)?)?;
    }
    Ok(())
}

/// Record the conversation's done-check against every skill it used.
pub fn note_done_check(store: &Store, session_id: &str, outcome: Outcome) {
    let key = format!("{USED}{session_id}");
    let names: Vec<String> = store.kv_get(&key).and_then(|v| serde_json::from_str(&v).ok()).unwrap_or_default();
    for name in names {
        let field = match outcome {
            Outcome::Passed => ScoreField::DonePass,
            Outcome::Failed => ScoreField::DoneFail,
            Outcome::NotRun => continue,
        };
        let _ = persist::bump_scorecard(store, &name, field);
        let result = match outcome {
            Outcome::Passed => ScoreField::Success,
            Outcome::Failed => ScoreField::Failure,
            Outcome::NotRun => continue,
        };
        let _ = persist::bump_scorecard(store, &name, result);
    }
}

/// An undo of a saved skill.
pub fn note_undo(store: &Store, skill: &str) {
    let name = skill.trim();
    if name.is_empty() {
        return;
    }
    let _ = persist::bump_scorecard(store, name, ScoreField::Undo);
}

pub fn skill_name_from_path(path: &str) -> Option<String> {
    let file = std::path::Path::new(path).file_name()?.to_str()?;
    file.strip_suffix(".md").map(str::to_string).or_else(|| {
        if file == "SKILL.md" {
            std::path::Path::new(path).parent()?.file_name()?.to_str().map(str::to_string)
        } else {
            None
        }
    })
}

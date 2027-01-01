//! Skill outcome scorecards: uses, done-check pass/fail, and undo counts.

use super::persist::{self, ScoreField};
use crate::done_check::Outcome;
use crate::store::Store;
use anyhow::Result;

const USED: &str = "skill_used:";

/// The skills a run read. A check at the end of another run says nothing about them.
#[derive(Default, serde::Serialize, serde::Deserialize)]
struct Used {
    run: Option<String>,
    names: Vec<String>,
}

fn used(store: &Store, key: &str) -> Used {
    let run = crate::agent::current_run().map(|r| r.run_id.clone());
    store.kv_get(key).and_then(|v| serde_json::from_str::<Used>(&v).ok()).filter(|u| u.run == run).unwrap_or(Used { run, names: vec![] })
}

/// A skill was read in this conversation.
pub fn note_use(store: &Store, session_id: &str, skill: &str) -> Result<()> {
    let name = skill.trim();
    if name.is_empty() {
        return Ok(());
    }
    persist::bump_scorecard(store, name, ScoreField::Uses)?;
    let key = format!("{USED}{session_id}");
    let mut used = used(store, &key);
    if !used.names.iter().any(|held| held.eq_ignore_ascii_case(name)) {
        used.names.push(name.to_string());
        store.kv_set(&key, &serde_json::to_string(&used)?)?;
    }
    Ok(())
}

/// Record a run's done-check against every skill that run used.
pub fn note_done_check(store: &Store, session_id: &str, outcome: Outcome) {
    let key = format!("{USED}{session_id}");
    for name in used(store, &key).names {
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
    let path = std::path::Path::new(path);
    let file = path.file_name()?.to_str()?;
    if file == "SKILL.md" {
        return path.parent()?.file_name()?.to_str().map(str::to_owned);
    }
    file.strip_suffix(".md").map(str::to_owned)
}

//! Who does what: each model's strengths, and the best assignment of roles to a team.
//!
//! Strength in a skill comes from one published test per skill (`benchmarks.json`, with its page and
//! date) and from Heron's own short check of the account (`check.rs`), when it has been run. Heron
//! says where every figure came from, and says "no data" instead of guessing. The owner's own choice
//! of roles always wins (`Team::roles`).

use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::sync::OnceLock;

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Role {
    Lead,
    Builder,
    Reviewer,
    Researcher,
}

pub const ROLES: [Role; 4] = [Role::Lead, Role::Builder, Role::Reviewer, Role::Researcher];

impl Role {
    pub fn name(self) -> &'static str {
        match self {
            Role::Lead => "lead",
            Role::Builder => "builder",
            Role::Reviewer => "reviewer",
            Role::Researcher => "researcher",
        }
    }

    pub fn skill(self) -> Skill {
        match self {
            Role::Lead => Skill::Planning,
            Role::Builder => Skill::Building,
            Role::Reviewer => Skill::Reviewing,
            Role::Researcher => Skill::Researching,
        }
    }

    /// How much a role's result matters to the whole: the builder does most of the work.
    fn weight(self) -> f64 {
        match self {
            Role::Builder => 1.3,
            Role::Lead => 1.2,
            Role::Reviewer => 1.0,
            Role::Researcher => 0.8,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Skill {
    Planning,
    Building,
    Reviewing,
    Researching,
}

pub const SKILLS: [Skill; 4] = [Skill::Planning, Skill::Building, Skill::Reviewing, Skill::Researching];

#[derive(Deserialize)]
struct Published {
    test: String,
    source: String,
    scores: BTreeMap<String, f64>,
}

#[derive(Deserialize)]
struct Table {
    read: String,
    skills: BTreeMap<Skill, Published>,
    /// The model each one followed, whose score stands in while it has none of its own.
    before: BTreeMap<String, String>,
}

fn table() -> &'static Table {
    static TABLE: OnceLock<Table> = OnceLock::new();
    TABLE.get_or_init(|| serde_json::from_str(include_str!("benchmarks.json")).expect("benchmarks.json"))
}

/// The date the published scores were read.
pub fn benchmarks_read() -> &'static str {
    &table().read
}

/// A model name as the table spells it: no vendor prefix, window suffix, dots or release date.
pub fn table_name(model: &str) -> String {
    static DATE: OnceLock<regex::Regex> = OnceLock::new();
    let date = DATE.get_or_init(|| regex::Regex::new(r"-(?:\d{8}|\d{4}-\d{2}-\d{2}|latest|preview)$").expect("a fixed pattern"));
    let name = model.trim().to_ascii_lowercase();
    let name = name.rsplit('/').next().unwrap_or("").split(['[', ':']).next().unwrap_or("").replace(['.', '_', ' '], "-");
    date.replace(&name, "").into_owned()
}

/// One figure behind a strength.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Evidence {
    pub test: String,
    /// The score as published, or Heron's own check, out of 100.
    pub score: f64,
    /// Where it was published. Empty for Heron's own check.
    pub source: String,
    /// The model measured, when it is not the one in use.
    pub stands_in: Option<String>,
}

/// How strong a model is at one skill, 0 to 1 among the models the test covers.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Strength {
    pub skill: Skill,
    pub value: f64,
    /// Empty: no data, and `value` is a neutral guess.
    pub evidence: Vec<Evidence>,
}

/// With no data at all a model is neither preferred nor ruled out.
const NO_DATA: f64 = 0.4;
const PUBLISHED_SHARE: f64 = 0.7;

pub fn strength(model: &str, skill: Skill, checked: Option<f64>) -> Strength {
    let mut evidence = vec![];
    let mut published = None;
    if let Some(p) = table().skills.get(&skill) {
        let name = table_name(model);
        let own = p.scores.get(&name).map(|s| (*s, None));
        let found = own.or_else(|| table().before.get(&name).and_then(|b| p.scores.get(b).map(|s| (*s, Some(b.clone())))));
        if let Some((score, stands_in)) = found {
            let low = p.scores.values().copied().fold(f64::INFINITY, f64::min);
            let high = p.scores.values().copied().fold(f64::NEG_INFINITY, f64::max);
            published = Some((score - low) / (high - low).max(f64::EPSILON));
            evidence.push(Evidence { test: p.test.clone(), score, source: p.source.clone(), stands_in });
        }
    }
    if let Some(c) = checked {
        evidence.push(Evidence { test: "Heron's own check".into(), score: (c * 100.0).round(), source: String::new(), stands_in: None });
    }
    let value = match (published, checked) {
        (Some(p), Some(c)) => p * PUBLISHED_SHARE + c * (1.0 - PUBLISHED_SHARE),
        (Some(p), None) => p,
        // The check is easier than the published tests, so passing it alone is not proof of strength.
        (None, Some(c)) => c * 0.6,
        (None, None) => NO_DATA,
    };
    Strength { skill, value, evidence }
}

/// The best assignment. `strengths[i]` holds member i's value for each role, in [`ROLES`] order.
/// The builder never reviews their own work, and every member gets a role. None with fewer than two
/// members or more than four.
pub fn assign(strengths: &[[f64; 4]]) -> Option<[usize; 4]> {
    let n = strengths.len();
    if !(2..=ROLES.len()).contains(&n) {
        return None;
    }
    let mut best: Option<(f64, [usize; 4])> = None;
    for code in 0..n.pow(4) {
        let pick = [code % n, code / n % n, code / (n * n) % n, code / (n * n * n) % n];
        if pick[1] == pick[2] {
            continue;
        }
        let mut load = vec![0; n];
        pick.iter().for_each(|m| load[*m] += 1);
        if load.contains(&0) || load.iter().any(|l| *l > 4usize.div_ceil(n)) {
            continue;
        }
        let total: f64 = ROLES.iter().enumerate().map(|(r, role)| strengths[pick[r]][r] * role.weight()).sum();
        // The first of equals wins, so the same team always gets the same roles.
        if best.is_none_or(|(b, _)| total > b + 1e-9) {
            best = Some((total, pick));
        }
    }
    best.map(|(_, pick)| pick)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(model: &str) -> [f64; 4] {
        ROLES.map(|r| strength(model, r.skill(), None).value)
    }

    #[test]
    fn the_table_is_complete_and_every_stand_in_exists() {
        let t = table();
        for skill in SKILLS {
            let p = &t.skills[&skill];
            assert!(p.source.starts_with("https://") && p.scores.len() > 5);
            assert!(p.scores.iter().all(|(name, s)| table_name(name) == *name && (0.0..=100.0).contains(s)));
        }
        for (model, before) in &t.before {
            assert!(t.skills.values().any(|p| p.scores.contains_key(before)), "{model} borrows from {before}, which has no score");
        }
    }

    #[test]
    fn model_names_are_matched_however_they_are_spelled() {
        for (raw, want) in [("anthropic/claude-sonnet-5.5", "claude-sonnet-5-5"), ("claude-opus-5-5[1m]", "claude-opus-5-5"), ("gpt-6.3-astra-2026-12-10", "gpt-6-3-astra"), ("models/gemini-4-carbon", "gemini-4-carbon"), ("claude-haiku-4-5-20251001", "claude-haiku-4-5")] {
            assert_eq!(table_name(raw), want);
        }
    }

    #[test]
    fn a_new_model_borrows_a_score_and_says_so_and_an_unknown_one_has_no_data() {
        let s = strength("claude-opus-5-6", Skill::Building, None);
        assert_eq!(s.evidence[0].stands_in.as_deref(), Some("claude-opus-5-5"));
        let unknown = strength("my-local-model", Skill::Building, None);
        assert!(unknown.evidence.is_empty() && unknown.value == NO_DATA);
        assert!(strength("my-local-model", Skill::Building, Some(1.0)).value > NO_DATA);
        let checked = strength("gpt-6.3-astra", Skill::Building, Some(0.0));
        assert!(checked.value < strength("gpt-6.3-astra", Skill::Building, None).value && checked.evidence.len() == 2);
    }

    #[test]
    fn roles_go_to_the_strongest_and_the_builder_never_reviews() {
        let team = [row("claude-opus-5-6"), row("gemini-4-carbon"), row("gpt-6.3-astra")];
        let pick = assign(&team).unwrap();
        assert_ne!(pick[1], pick[2]);
        assert_eq!(pick[1], 2, "GPT-6.3 Astra leads the building test");
        for n in 2..=4 {
            let pick = assign(&vec![[0.5; 4]; n]).unwrap();
            assert!((0..n).all(|m| pick.contains(&m)) && pick[1] != pick[2], "{n} members");
        }
        assert_eq!(assign(&[[0.5; 4]]), None);
        assert_eq!(assign(&[[0.5; 4]; 5]), None);
    }
}

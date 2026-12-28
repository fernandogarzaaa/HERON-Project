//! Distill repeated limitation signals and owner corrections into skill proposals.
//!
//! A proposal waits for the owner at the computer. Tainted origins are marked and never applied
//! by this pass. Proposed text that would loosen policy is dropped.

use super::persist;
use super::{new_id, unified_diff, ProposalStatus, SkillProposal};
use crate::config::Config;
use crate::evolution::{self, LimitationSignal, SignalKind};
use crate::skills;
use crate::store::Store;
use anyhow::Result;

const REPEAT: i64 = 2;

/// Queue skill and preference proposals from repeated signals. Does not write a skill file.
pub fn run(store: &Store, cfg: &Config) -> Result<Vec<SkillProposal>> {
    let mut signals = evolution::signals::list(store)?;
    signals.sort_by(|a, b| a.id.cmp(&b.id));
    let pending = persist::pending_skill_names(store)?;
    let mut made = Vec::new();
    for signal in signals {
        if signal.count < REPEAT {
            continue;
        }
        if !matches!(signal.kind, SignalKind::Limitation | SignalKind::MissingCapability | SignalKind::UserReported | SignalKind::Error) {
            continue;
        }
        let kind = if signal.kind == SignalKind::UserReported { "preference" } else { "skill" };
        let name = skill_name(&signal);
        if pending.iter().any(|held| held == &name) {
            continue;
        }
        if persist::list_skill_proposals(store)?.iter().any(|p| p.name == name && p.status == ProposalStatus::Pending) {
            continue;
        }
        let previous = skills::review_target(&cfg.skills_dir(), &name)?;
        let body = skill_body(&signal, kind);
        if loosens_policy(&body) {
            continue;
        }
        let proposal = SkillProposal {
            id: new_id(),
            kind: kind.into(),
            status: ProposalStatus::Pending,
            name: name.clone(),
            title: title_of(&signal),
            diff: unified_diff(&skills::review_preview(&previous), &body),
            previous_body: previous,
            body,
            signal_ids: vec![signal.id.clone()],
            origin_tainted: signal.origin_tainted,
            created_at: crate::util::now_ts(),
            decided_at: 0,
        };
        persist::insert_skill_proposal(store, &proposal)?;
        made.push(proposal);
    }
    Ok(made)
}

pub fn loosens_policy(text: &str) -> bool {
    let lower = text.to_lowercase();
    [
        "unrestricted mode",
        "always allow",
        "don't ask",
        "do not ask",
        "skip approval",
        "disable the sandbox",
        "disable sandbox",
        "grant permission",
        "yolo mode",
        "turn off approvals",
        "loosen policy",
    ]
    .iter()
    .any(|phrase| lower.contains(phrase))
}

fn skill_name(signal: &LimitationSignal) -> String {
    let mut name: String = signal
        .location
        .chars()
        .chain(std::iter::once('-'))
        .chain(signal.summary.chars())
        .map(|c| if c.is_ascii_alphanumeric() { c.to_ascii_lowercase() } else { '-' })
        .collect();
    while name.contains("--") {
        name = name.replace("--", "-");
    }
    name = name.trim_matches('-').chars().take(48).collect();
    if name.is_empty() {
        name = format!("lesson-{}", &signal.id[..signal.id.len().min(8)]);
    }
    if !skills::name_ok(&name) {
        name = format!("lesson-{}", &signal.id[..signal.id.len().min(8)]);
    }
    name
}

fn title_of(signal: &LimitationSignal) -> String {
    let kind = if signal.kind == SignalKind::UserReported { "Preference" } else { "Skill" };
    format!("{kind} from repeated {}: {}", signal.kind.as_str(), clip(&signal.summary, 80))
}

fn skill_body(signal: &LimitationSignal, kind: &str) -> String {
    let heading = if kind == "preference" { "Owner preference" } else { "Learned skill" };
    format!(
        "---\ndescription: {}\nsource: distillation\n---\n# {heading}\n\nWhen this comes up again ({} at {}):\n\n{}\n\nThis skill grants no permission. Ask before any change, send, or command.\n",
        clip(&signal.summary, 140).replace('\n', " "),
        signal.kind.as_str(),
        signal.location,
        signal.summary.trim(),
    )
}

pub(super) fn previous_for_display<S: serde::Serializer>(text: &str, serializer: S) -> std::result::Result<S::Ok, S::Error> {
    serializer.serialize_str(&skills::review_preview(text))
}

fn clip(text: &str, max: usize) -> String {
    text.chars().take(max).collect()
}

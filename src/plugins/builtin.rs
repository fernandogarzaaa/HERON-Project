//! The plugins that ship with HERON. Their text is part of the program.

use super::{App, Plugin, Skill, OWN};

fn skill(name: &str, about: &str, body: &str) -> Skill {
    Skill { name: name.into(), about: about.into(), body: body.trim().into(), files: Default::default() }
}

fn plugin(id: &str, name: &str, about: &str, apps: &[&str], skills: Vec<Skill>) -> Plugin {
    let apps = apps.iter().filter_map(|id| crate::connect::catalog::find(id)).map(|e| App { name: e.name.into(), url: e.url.into(), id: e.id.into() }).collect();
    Plugin { id: id.into(), name: name.into(), about: about.into(), author: "HERON".into(), version: env!("CARGO_PKG_VERSION").into(), source: format!("{OWN}{id}"), enabled: true, apps, skills, ..Default::default() }
}

pub fn all() -> Vec<Plugin> {
    vec![
        plugin("meetings", "Meetings", "Walk in prepared, and leave with the follow-up written.", &["granola", "fireflies", "notion"], vec![
            skill("prepare", "Prepare the user for a meeting: who, why, what was agreed last time.", include_str!("builtin/meetings-prepare.md")),
            skill("follow-up", "After a meeting: decisions, who does what, and a draft message.", include_str!("builtin/meetings-follow-up.md")),
        ]),
        plugin("inbox", "Inbox and calendar", "Find what needs an answer today, and plan the day around it.", &[], vec![
            skill("triage", "Sort recent email into what needs the user, what can wait, and what to ignore.", include_str!("builtin/inbox-triage.md")),
            skill("plan-day", "Plan the day from the calendar, open tasks and waiting email.", include_str!("builtin/inbox-plan-day.md")),
        ]),
        plugin("research", "Research", "Answers with their sources, and comparisons you can decide from.", &["exa", "deepwiki", "huggingface"], vec![
            skill("brief", "Research a question and write a short brief with sources.", include_str!("builtin/research-brief.md")),
            skill("compare", "Compare products or options side by side and recommend one.", include_str!("builtin/research-compare.md")),
        ]),
        plugin("product", "Product planning", "Turn an idea into a plan people can build from, and report on it.", &["linear", "notion", "github"], vec![
            skill("write-spec", "Turn an idea into a short spec: the problem, the plan, how to tell it works.", include_str!("builtin/product-write-spec.md")),
            skill("weekly-update", "Write a weekly progress update from issues, notes and recent work.", include_str!("builtin/product-weekly-update.md")),
        ]),
    ]
}

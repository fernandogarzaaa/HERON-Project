//! Levels: an agent gets better known for the kind of work it finishes most.
//!
//! They are for fun only. A level is a name and nothing more: nothing that decides what an agent may do
//! reads this module. A job counts when it really finished ([`Store::finish_job`]) and made or changed
//! something ([`makes`]), under the kind of tool that did most of it. Only the counts are kept.

use crate::store::Store;
use anyhow::Result;
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;

fn key(agent: &str) -> String {
    format!("work_kinds:{agent}")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Kind {
    Email,
    Writing,
    Research,
    Code,
    Files,
    Planning,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Email => "Email",
            Kind::Writing => "Writing",
            Kind::Research => "Research",
            Kind::Code => "Code",
            Kind::Files => "Files",
            Kind::Planning => "Planning",
        }
    }

    /// What an agent is called at levels 1 and 2, 3 to 5, and from 6.
    fn titles(self) -> [&'static str; 3] {
        match self {
            Kind::Email => ["Letter opener", "Inbox regular", "Postmaster"],
            Kind::Writing => ["Note taker", "Wordsmith", "Storyteller"],
            Kind::Research => ["Curious one", "Fact finder", "Librarian"],
            Kind::Code => ["Tinkerer", "Bug catcher", "Toolmaker"],
            Kind::Files => ["Tidier", "Archivist", "Keeper of folders"],
            Kind::Planning => ["List maker", "Day planner", "Navigator"],
        }
    }
}

/// What kind of work a tool does, and how much one use of it says about the job: making something says
/// more than looking something up. `about` is the line shown for the call, which names the file.
pub fn kind_of(tool: &str, about: &str) -> Option<(Kind, u32)> {
    let made = 3;
    Some(match tool {
        "draft_email" => (Kind::Email, made),
        "create_document" | "create_slides" | "save_meeting_notes" => (Kind::Writing, made),
        "write_file" | "edit_file" => (kind_of_file(about), made),
        "shell" | "dev_server" | "vm_exec" | "vm_task" | "vm_gui" => (Kind::Code, 1),
        "read_file" | "list_dir" | "find_files" | "search_files" => (Kind::Files, 1),
        "task_add" | "task_update" | "schedule_add" | "schedule_remove" | "save_automation" => (Kind::Planning, made),
        "task_list" | "schedule_list" | "upcoming_events" => (Kind::Planning, 1),
        "web_search" | "web_fetch" | "browser_open" | "browser_read" | "search_knowledge" | "session_search" | "read_meeting" => (Kind::Research, 1),
        // A connected app: its name and its tool's name say what it is for.
        app if app.contains("__") => {
            let app = app.to_ascii_lowercase();
            let has = |words: &[&str]| words.iter().any(|w| app.contains(w));
            if has(&["mail", "outlook", "inbox"]) {
                (Kind::Email, 2)
            } else if has(&["calendar", "todo", "linear", "jira", "asana", "trello"]) {
                (Kind::Planning, 2)
            } else if has(&["github", "gitlab", "sentry"]) {
                (Kind::Code, 2)
            } else if has(&["notion", "docs", "document"]) {
                (Kind::Writing, 2)
            } else if has(&["drive", "dropbox", "box"]) {
                (Kind::Files, 2)
            } else {
                return None;
            }
        }
        _ => return None,
    })
}

/// Whether a call makes, changes or sends something, by the effect it was allowed under
/// ([`crate::permissions::Effect::label`]). Looking something up does not, and neither does a note Heron keeps for itself.
pub fn makes(tool: &str, effect: &str) -> bool {
    !matches!(tool, "remember" | "forget") && matches!(effect, "state" | "write" | "sensitive-write" | "exec" | "external" | "DANGEROUS")
}

fn kind_of_file(about: &str) -> Kind {
    const CODE: &[&str] = &["rs", "py", "js", "ts", "tsx", "jsx", "swift", "go", "java", "kt", "c", "h", "cpp", "cs", "rb", "php", "sh", "sql", "html", "css", "toml", "yaml", "yml", "json"];
    const WORDS: &[&str] = &["md", "txt", "doc", "docx", "rtf", "tex", "pptx"];
    let endings = about.split(|c: char| c.is_whitespace() || "'\"`(),:".contains(c)).filter_map(|word| word.rsplit_once('.').map(|(_, end)| end.to_ascii_lowercase()));
    for end in endings {
        if CODE.contains(&end.as_str()) {
            return Kind::Code;
        }
        if WORDS.contains(&end.as_str()) {
            return Kind::Writing;
        }
    }
    Kind::Files
}

/// The kind a job counts under: the one its tools say most about.
pub fn main_kind(weights: &BTreeMap<Kind, u32>) -> Option<Kind> {
    weights.iter().max_by(|a, b| a.1.cmp(b.1).then(b.0.cmp(a.0))).map(|(kind, _)| *kind)
}

/// How many jobs a level takes: 1, 3, 6, 10. Each step is one job longer than the last.
fn needed(level: u32) -> u32 {
    level * (level + 1) / 2
}

fn level(jobs: u32) -> u32 {
    (1..).take_while(|l| needed(*l) <= jobs).last().unwrap_or(0)
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
struct Work {
    jobs: BTreeMap<Kind, u32>,
    /// When the agent last reached a level at what it is known for.
    #[serde(default)]
    rose_at: i64,
}

/// What an agent is known for.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Rank {
    pub kind: Kind,
    pub kind_name: &'static str,
    pub level: u32,
    pub title: &'static str,
    /// Finished jobs of this kind, and how many the next level takes.
    pub jobs: u32,
    pub next: u32,
    #[serde(skip)]
    pub rose_at: i64,
}

impl Work {
    fn rank(&self) -> Option<Rank> {
        let kind = main_kind(&self.jobs)?;
        let jobs = self.jobs[&kind];
        let level = level(jobs);
        let step = match level {
            0 => return None,
            1..=2 => 0,
            3..=5 => 1,
            _ => 2,
        };
        Some(Rank { kind, kind_name: kind.name(), level, title: kind.titles()[step], jobs, next: needed(level + 1), rose_at: self.rose_at })
    }
}

fn load(text: Option<String>) -> Work {
    text.and_then(|text| serde_json::from_str(&text).ok()).unwrap_or_default()
}

/// Count one finished job.
pub fn add(store: &Store, agent: &str, kind: Kind, now: i64) -> Result<()> {
    store.kv_update(&key(agent), |old| {
        let mut work = load(old);
        let before = work.rank();
        *work.jobs.entry(kind).or_default() += 1;
        if work.rank().is_some_and(|after| before.is_none_or(|b| after.kind == b.kind && after.level > b.level)) {
            work.rose_at = now;
        }
        serde_json::to_string(&work).unwrap_or_else(|_| "{}".into())
    })?;
    Ok(())
}

/// None until its first finished job of a kind Heron knows.
pub fn rank(store: &Store, agent: &str) -> Option<Rank> {
    load(store.kv_get(&key(agent))).rank()
}

/// An agent that was removed leaves nothing behind.
pub fn forget(store: &Store, agent: &str) -> Result<()> {
    store.kv_delete(&key(agent))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_level_takes_one_job_more_each_time() {
        assert_eq!([0, 1, 2, 3, 5, 6, 9, 10, 20, 21].map(level), [0, 1, 1, 2, 2, 3, 3, 4, 5, 6]);
    }

    #[test]
    fn an_agent_is_known_for_what_it_finishes_most() {
        let store = Store::in_memory().unwrap();
        assert_eq!(rank(&store, "mango"), None);
        for (kind, at) in [(Kind::Email, 1), (Kind::Code, 2), (Kind::Email, 3), (Kind::Email, 4), (Kind::Email, 5)] {
            add(&store, "mango", kind, at).unwrap();
        }
        let known = rank(&store, "mango").unwrap();
        assert_eq!((known.kind, known.level, known.title, known.jobs, known.next, known.rose_at), (Kind::Email, 2, "Letter opener", 4, 6, 4));
        for _ in 0..2 {
            add(&store, "mango", Kind::Email, 9).unwrap();
        }
        assert_eq!((rank(&store, "mango").unwrap().title, rank(&store, "heron")), ("Inbox regular", None));
        forget(&store, "mango").unwrap();
        assert_eq!(rank(&store, "mango"), None);
    }

    #[test]
    fn only_a_call_that_leaves_something_behind_makes_something() {
        use crate::permissions::Effect::*;
        for (tool, effect, made) in [("write_file", WorkspaceWrite, true), ("shell", ProcessExec, true), ("app__gmail__send_message", ExternalWrite, true), ("task_add", LocalStateWrite, true), ("shell", LocalRead, false), ("read_file", SensitiveRead, false), ("web_search", NetworkRead, false), ("web_fetch", NetworkEgress, false), ("read_file", OutsideRead, false), ("remember", LocalStateWrite, false)] {
            assert_eq!(makes(tool, effect.label()), made, "{tool} {effect:?}");
        }
    }

    #[test]
    fn the_tools_say_what_kind_of_job_it_was() {
        let job = |tools: &[(&str, &str)]| {
            let mut weights = BTreeMap::new();
            for (kind, weight) in tools.iter().filter_map(|(tool, about)| kind_of(tool, about)) {
                *weights.entry(kind).or_default() += weight;
            }
            main_kind(&weights)
        };
        assert_eq!(job(&[("read_file", "src/a.rs"), ("read_file", "src/b.rs"), ("edit_file", "Edit src/a.rs"), ("shell", "cargo test")]), Some(Kind::Code));
        assert_eq!(job(&[("web_search", ""), ("web_fetch", ""), ("write_file", "Write 'notes/Trip plan.md'")]), Some(Kind::Writing));
        assert_eq!(job(&[("web_search", ""), ("web_fetch", ""), ("read_file", "")]), Some(Kind::Research));
        assert_eq!(job(&[("app__gmail__send_message", "")]), Some(Kind::Email));
        assert_eq!(job(&[("write_file", "photos/list.csv")]), Some(Kind::Files));
        assert_eq!(job(&[("remember", ""), ("mcp__thing__go", "")]), None);
    }
}

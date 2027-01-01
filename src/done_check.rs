//! Work counts as done only when a check passes.
//!
//! The owner names a command for a conversation or a bot, such as `npm test`. When a turn changed
//! something and the model says it is finished, Heron runs that command itself. If it fails, the model
//! gets the output and goes on; after the last try the reply says that the work is not done. What the
//! model says about its own work never counts as the check.
//!
//! The command is an ordinary call of the `shell` tool: the same rules, approvals and sandbox. Only the
//! owner sets it, through Heron's own screens; no tool can.

use crate::llm::{FunctionCall, ToolCall};
use crate::permissions::Effect;
use crate::store::Store;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::json;

const DEFAULT_TRIES: u32 = 3;
const MOST_TRIES: u32 = 10;
/// The longest the shell tool lets one command run.
const TIMEOUT_SECS: u64 = 1800;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Check {
    /// Empty in a conversation: no check there, whatever its agent has.
    pub command: String,
    /// How often it may fail before the turn ends.
    #[serde(default = "default_tries")]
    pub tries: u32,
}

fn default_tries() -> u32 {
    DEFAULT_TRIES
}

/// How the last check of a conversation ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Outcome {
    Passed,
    Failed,
    /// Refused, or it could not start: nothing is known about the work.
    NotRun,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Receipt {
    pub outcome: Outcome,
    pub command: String,
    pub tries: u32,
    pub at: i64,
}

impl Receipt {
    /// For the owner, at the end of the reply.
    pub fn text(&self) -> String {
        let command = &self.command;
        match self.outcome {
            Outcome::Passed => format!("Checked: `{command}` passed."),
            Outcome::Failed if self.tries == 1 => format!("Not done yet: `{command}` failed."),
            Outcome::Failed => format!("Not done yet: `{command}` still fails after {} tries.", self.tries),
            Outcome::NotRun => format!("Not checked: `{command}` was not run, so nobody knows yet whether this works."),
        }
    }
}

impl Check {
    /// As the owner typed it, tidied.
    pub fn new(command: &str, tries: Option<u32>) -> Result<Check> {
        let command = command.trim();
        if command.chars().count() > 500 || command.chars().any(char::is_control) {
            bail!("A check is one line of at most 500 characters.");
        }
        let tries = tries.unwrap_or(DEFAULT_TRIES);
        if !(1..=MOST_TRIES).contains(&tries) {
            bail!("A check can be tried 1 to {MOST_TRIES} times.");
        }
        Ok(Check { command: command.into(), tries })
    }

    pub(crate) fn call(&self) -> ToolCall {
        let arguments = json!({"command": self.command, "timeout_secs": TIMEOUT_SECS}).to_string();
        ToolCall { id: format!("check_{}", uuid::Uuid::new_v4().simple()), kind: "function".into(), function: FunctionCall { name: "shell".into(), arguments } }
    }
}

/// What the model reads below the output of a check that failed.
pub(crate) const AGAIN: &str = "\n\n[Heron ran the check the user set for this work, and it failed, so the work is not done. Find the cause and fix it. Do not weaken or skip the check. Heron runs it again when you are finished.]";

/// Does a call that did this leave something to check?
pub(crate) fn counts_as_work(effect: Effect) -> bool {
    matches!(effect, Effect::WorkspaceWrite | Effect::SensitiveWrite | Effect::ProcessExec | Effect::Privileged)
}

fn session_key(id: &str) -> String {
    format!("check:{id}")
}

fn agent_key(id: &str) -> String {
    format!("check_agent:{id}")
}

fn result_key(id: &str) -> String {
    format!("check_result:{id}")
}

fn read<T: serde::de::DeserializeOwned>(store: &Store, key: &str) -> Option<T> {
    store.kv_get(key).and_then(|raw| serde_json::from_str(&raw).ok())
}

fn save<T: Serialize>(store: &Store, key: &str, value: Option<&T>) -> Result<()> {
    match value {
        Some(v) => store.kv_set(key, &serde_json::to_string(v)?),
        None => store.kv_delete(key),
    }
}

pub fn of_session(store: &Store, session_id: &str) -> Option<Check> {
    read(store, &session_key(session_id))
}

/// Set a conversation's own check. None: its agent's counts again.
pub fn set_session(store: &Store, session_id: &str, check: Option<&Check>) -> Result<()> {
    save(store, &session_key(session_id), check)
}

/// `agent_id` is `heron` for the default agent.
pub fn of_agent(store: &Store, agent_id: &str) -> Option<Check> {
    read(store, &agent_key(agent_id))
}

pub fn set_agent(store: &Store, agent_id: &str, check: Option<&Check>) -> Result<()> {
    save(store, &agent_key(agent_id), check.filter(|c| !c.command.is_empty()))
}

/// The check that ends a turn of this conversation.
pub fn chosen(store: &Store, session_id: &str) -> Option<Check> {
    of_session(store, session_id).or_else(|| of_agent(store, &crate::agents::session_agent(store, session_id))).filter(|c| !c.command.is_empty())
}

pub fn last(store: &Store, session_id: &str) -> Option<Receipt> {
    read(store, &result_key(session_id))
}

pub(crate) fn note(store: &Store, session_id: &str, receipt: &Receipt) {
    let _ = save(store, &result_key(session_id), Some(receipt));
    crate::self_evolution::scorecard::note_done_check(store, session_id, receipt.outcome);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_conversation_can_have_its_own_check_or_none() {
        let store = Store::in_memory().unwrap();
        assert_eq!(chosen(&store, "s"), None);
        let bots = Check::new(" npm test ", None).unwrap();
        assert_eq!((bots.command.as_str(), bots.tries), ("npm test", 3));
        set_agent(&store, "heron", Some(&bots)).unwrap();
        assert_eq!(chosen(&store, "s"), Some(bots.clone()));
        let own = Check::new("make check", Some(1)).unwrap();
        set_session(&store, "s", Some(&own)).unwrap();
        assert_eq!(chosen(&store, "s"), Some(own));
        set_session(&store, "s", Some(&Check::new("", None).unwrap())).unwrap();
        assert_eq!(chosen(&store, "s"), None, "switched off here");
        set_session(&store, "s", None).unwrap();
        assert_eq!(chosen(&store, "s"), Some(bots));
    }

    use crate::agent::{tests::agent_with, Agent, EventSink, Session};
    use crate::llm::{Message, ScriptedLlm};
    use crate::permissions::{Approval, ApprovalRequest, Approver, Mode};
    use std::sync::Arc;

    /// Says yes to everything but commands, when `commands` is false.
    struct Owner {
        commands: bool,
    }

    #[async_trait::async_trait]
    impl Approver for Owner {
        async fn approve(&self, req: &ApprovalRequest) -> Approval {
            if req.tool != "shell" || self.commands { Approval::Once } else { Approval::Deny(None) }
        }
        fn live(&self) -> bool {
            true
        }
    }

    fn writes(file: &str) -> Message {
        let arguments = json!({"path": file, "content": "x"}).to_string();
        Message { tool_calls: vec![ToolCall { id: format!("w-{file}"), kind: "function".into(), function: FunctionCall { name: "write_file".into(), arguments } }], ..Message::assistant("") }
    }

    /// A turn with these model replies, under a check that passes once `fixed.txt` is there.
    async fn turn(replies: Vec<Message>, commands: bool) -> (Agent, Arc<ScriptedLlm>, Session, String, tempfile::TempDir) {
        let dir = tempfile::tempdir().unwrap();
        let (agent, llm) = agent_with(ScriptedLlm::new(replies), Mode::Ask, Arc::new(Owner { commands }), dir.path());
        let mut session = Session::create(&agent.store, "").unwrap();
        set_session(&agent.store, &session.id, Some(&Check::new("test -f fixed.txt", Some(2)).unwrap())).unwrap();
        let sink: EventSink = Arc::new(|_| {});
        let said = agent.run_turn(&mut session, "do it", &sink).await.unwrap();
        (agent, llm, session, said, dir)
    }

    #[tokio::test]
    async fn a_step_limit_after_a_write_keeps_the_same_warning_live_and_on_reload() {
        let dir = tempfile::tempdir().unwrap();
        let llm = ScriptedLlm::new(vec![writes("sample.txt"), Message::assistant("All done.")]);
        let (mut agent, _) = agent_with(llm, Mode::Ask, Arc::new(Owner { commands: false }), dir.path());
        Arc::make_mut(&mut agent.cfg).agent.max_steps = 1;
        let mut session = Session::create(&agent.store, "").unwrap();
        set_session(&agent.store, &session.id, Some(&Check::new("private-local-check", None).unwrap())).unwrap();
        let live = Arc::new(std::sync::Mutex::new(String::new()));
        let copy = live.clone();
        let sink: EventSink = Arc::new(move |event| {
            if let crate::agent::Event::Text(delta) = event {
                copy.lock().unwrap().push_str(&delta);
            }
        });
        let reply = agent.run_turn(&mut session, "Write a sample.", &sink).await.unwrap();
        assert_eq!(std::fs::read_to_string(dir.path().join("sample.txt")).unwrap(), "x");
        assert!(last(&agent.store, &session.id).is_none());
        let warning = reply.lines().find(|line| line.starts_with("Not verified")).unwrap();
        assert!(!warning.contains("private-local-check"));
        assert_eq!(reply.matches("Not verified").count(), 1);
        assert_eq!(live.lock().unwrap().matches(warning).count(), 1);
        let messages = agent.store.load_messages(&session.id).unwrap();
        assert_eq!(messages.iter().filter(|m| m.text().contains(warning)).count(), 1);
        assert_eq!(messages.last().unwrap().text(), reply);
        assert!(reply.starts_with("All done."));
        let saved = agent.store.kv_get(&format!("verify:{}", session.id)).unwrap();
        assert_eq!(serde_json::from_str::<serde_json::Value>(&saved).unwrap()["kind"], "unverified");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn work_goes_on_until_the_check_passes() {
        let (agent, llm, session, said, _dir) = turn(vec![writes("a.txt"), Message::assistant("Done."), writes("fixed.txt"), Message::assistant("Now it is.")], true).await;
        assert_eq!(said, "Now it is.\n\nChecked: `test -f fixed.txt` passed.");
        let asked = llm.requests.lock().unwrap();
        assert_eq!(asked.len(), 4);
        assert!(asked[2].messages.last().unwrap().text().ends_with(AGAIN), "the failure goes back to the model");
        let last = last(&agent.store, &session.id).unwrap();
        assert_eq!((last.outcome, last.tries), (Outcome::Passed, 2));
        assert_eq!(agent.store.load_messages(&session.id).unwrap().len(), session.messages.len(), "all of it is saved");
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn work_that_never_passes_is_not_called_done() {
        let (agent, _, session, said, _dir) = turn(vec![writes("a.txt"), Message::assistant("Done."), Message::assistant("Really done.")], true).await;
        assert_eq!(said, "Really done.\n\nNot done yet: `test -f fixed.txt` still fails after 2 tries.");
        assert_eq!(last(&agent.store, &session.id).unwrap().outcome, Outcome::Failed);
    }

    #[tokio::test]
    async fn a_check_the_owner_refuses_proves_nothing() {
        let (agent, _, session, said, _dir) = turn(vec![writes("fixed.txt"), Message::assistant("Done.")], false).await;
        assert!(said.contains("Not checked"), "{said}");
        assert_eq!(last(&agent.store, &session.id).unwrap().outcome, Outcome::NotRun);
    }

    #[tokio::test]
    async fn an_answer_that_changed_nothing_is_not_checked() {
        let (agent, _, session, said, _dir) = turn(vec![Message::assistant("Four.")], true).await;
        assert_eq!(said, "Four.");
        assert_eq!(last(&agent.store, &session.id), None);
    }

    #[test]
    fn a_check_is_one_line_and_ends() {
        assert!(Check::new("npm test\nrm -rf x", None).is_err());
        assert!(Check::new(&"x".repeat(501), None).is_err());
        assert!(Check::new("x", Some(0)).is_err() && Check::new("x", Some(11)).is_err());
    }
}

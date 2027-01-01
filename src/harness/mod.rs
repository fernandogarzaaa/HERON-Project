//! Which program leads the work of a turn: Heron's own agent, or another company's coding agent.
//!
//! Heron's own agent asks its model for one step at a time. Claude Code and Codex bring their own way of
//! working: how they plan, keep going, recover and shorten a long conversation. With a harness chosen,
//! one process of it lives for the whole turn and leads the work, and Heron gives it the tools.
//!
//! What a harness never gets:
//! - Tools of its own. It is started without any, and the turn ends with an error when it reports one.
//! - A way around Heron. Every tool it asks for comes back to the agent as an ordinary tool call, so
//!   permissions, approvals, the sandbox, the activity log, undo and the step limits are the same ones
//!   (`Agent::execute_typed`). No flag that skips approvals is ever passed.
//! - The project. It runs in an empty folder, as the CLI providers do ([`crate::cli_llm`]).
//!
//! [`HarnessLlm`] is therefore an [`Llm`]: a call to `chat` ends when the harness asks for tools or is
//! finished, and the next call hands it the results. When the conversation it is given is not the one the
//! process is in the middle of, the process is replaced by a new one that is told the conversation.

mod claude;
mod codex;
#[cfg(test)]
mod tests;

use crate::accounts::SETTINGS;
use crate::cli_llm::{self, CliLlm};
use crate::config::Config;
use crate::llm::{ChatRequest, ChatResponse, DeltaFn, FunctionCall, ImagePart, Llm, Message, SwappableLlm, ToolCall, Usage};
use crate::store::Store;
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};
use std::collections::{HashMap, HashSet};
use std::sync::{Arc, Mutex};
use std::time::Duration;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader};

/// How long to wait for more tool requests after one arrived, so that several made together are one step.
const TOGETHER: Duration = Duration::from_millis(80);

/// The tool for calling what was not described yet when the harness started: its own list is fixed.
const CALL_TOOL: &str = "call_tool";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Harness {
    Heron,
    ClaudeCode,
    Codex,
}

impl Harness {
    pub const ALL: [Harness; 3] = [Harness::Heron, Harness::ClaudeCode, Harness::Codex];

    pub fn id(self) -> &'static str {
        match self {
            Harness::Heron => "heron",
            Harness::ClaudeCode => "claude-code",
            Harness::Codex => "codex",
        }
    }

    pub fn name(self) -> &'static str {
        match self {
            Harness::Heron => "Heron",
            Harness::ClaudeCode => "Claude Code",
            Harness::Codex => "Codex",
        }
    }

    pub fn parse(id: &str) -> Option<Harness> {
        Self::ALL.into_iter().find(|h| h.id() == id)
    }

    /// The model provider it signs in with. None: it works with every model.
    pub fn provider(self) -> Option<&'static str> {
        match self {
            Harness::Heron => None,
            Harness::ClaudeCode => Some("claude-cli"),
            Harness::Codex => Some("codex-cli"),
        }
    }

    pub fn works_with(self, provider: &str) -> bool {
        self.provider().is_none_or(|p| p == provider.trim())
    }

    /// Why it can't lead work on this provider, for the owner.
    pub fn unfit(self, provider: &str) -> Option<String> {
        let sign_in = match self {
            _ if self.works_with(provider) => return None,
            Harness::Codex => "ChatGPT",
            _ => "Claude",
        };
        Some(format!("{} works only with a {sign_in} sign-in. Choose an account that uses one first.", self.name()))
    }
}

const HERON_KEY: &str = "harness_heron";

fn session_key(session_id: &str) -> String {
    format!("harness:{session_id}")
}

/// The harness of the default agent, which is not a saved one. Auto reads as Heron here;
/// the turn loop asks [`auto_for`] and then the router.
pub fn herons(store: &Store) -> Harness {
    store.kv_get(HERON_KEY).and_then(|id| Harness::parse(&id)).unwrap_or(Harness::Heron)
}

pub fn set_herons(store: &Store, harness: Harness) -> Result<()> {
    store.kv_set(HERON_KEY, harness.id())
}

pub fn set_herons_auto(store: &Store) -> Result<()> {
    store.kv_set(HERON_KEY, "auto")
}

pub fn herons_auto(store: &Store) -> bool {
    store.kv_get(HERON_KEY).as_deref() == Some("auto")
}

/// What was chosen for this conversation alone.
pub fn of_session(store: &Store, session_id: &str) -> Option<Harness> {
    store.kv_get(&session_key(session_id)).and_then(|id| Harness::parse(&id))
}

/// Choose for one conversation. None: its agent's choice counts again.
pub fn set_session(store: &Store, session_id: &str, harness: Option<Harness>) -> Result<()> {
    match harness {
        Some(h) => store.kv_set(&session_key(session_id), h.id()),
        None => store.kv_delete(&session_key(session_id)),
    }
}

pub fn set_session_auto(store: &Store, session_id: &str) -> Result<()> {
    store.kv_set(&session_key(session_id), "auto")
}

pub fn session_auto(store: &Store, session_id: &str) -> bool {
    store.kv_get(&session_key(session_id)).as_deref() == Some("auto")
}

/// Who leads a conversation's work: its own choice, or else its agent's.
pub fn chosen(store: &Store, session_id: &str, agent: Option<&crate::agents::NamedAgent>) -> Harness {
    of_session(store, session_id).unwrap_or_else(|| match agent {
        Some(a) => a.harness(),
        None => herons(store),
    })
}

/// True when this conversation asked the router to pick a harness.
pub fn auto_for(store: &Store, session_id: &str, agent: Option<&crate::agents::NamedAgent>) -> bool {
    if session_auto(store, session_id) {
        return true;
    }
    if of_session(store, session_id).is_some() {
        return false;
    }
    match agent {
        Some(_) => false,
        None => herons_auto(store),
    }
}

/// What it takes to start a harness for a turn, and one more for each helper the turn sends out: a
/// process follows a single conversation.
#[derive(Clone)]
pub struct Seat {
    pub harness: Harness,
    /// What the turn's account runs under.
    pub cfg: Arc<Config>,
    /// The owner's own settings.
    pub settings: Arc<Config>,
    pub main: Arc<dyn Llm>,
    pub store: Store,
}

impl Seat {
    /// A fresh harness, with the owner's other accounts behind it as with any model.
    pub fn open(&self) -> Result<Arc<dyn Llm>> {
        let plain = CliLlm::from_config(self.cfg.clone(), Some(self.store.clone()))?;
        let metered = SwappableLlm::new(Arc::new(HarnessLlm::new(self.harness, plain)?));
        metered.meter_and_stand_by(self.store.clone(), (*self.cfg).clone());
        Ok(Arc::new(crate::llm::standby::OnAccount { own: Arc::new(metered), cfg: self.cfg.clone(), settings: self.settings.clone(), main: self.main.clone(), store: self.store.clone() }))
    }
}

/// The account id a configuration runs on.
pub(crate) fn account_of(cfg: &Config) -> &str {
    if cfg.llm.account.is_empty() { SETTINGS } else { &cfg.llm.account }
}

/// A tool the harness asked for.
#[derive(Debug, Clone, PartialEq)]
struct Ask {
    id: String,
    name: String,
    arguments: Value,
}

/// What one line from the harness means.
#[derive(Debug, PartialEq)]
enum Act {
    Send(Value),
    Text(String),
    Ask(Ask),
    /// It has said all it asks for in this step.
    Asked,
    Usage(Usage),
    Done,
    Failed(String),
}

/// What a harness is told when it starts.
struct Opening<'a> {
    instructions: String,
    prompt: String,
    images: Vec<&'a ImagePart>,
    tools: Vec<Tool>,
    model: Option<String>,
    folder: String,
}

struct Tool {
    name: String,
    description: String,
    schema: Value,
}

/// The way one harness talks. Holds no process, so it is tested on its own.
trait Wire: Send + Sync {
    /// The first lines to send.
    fn open(&mut self) -> Vec<Value>;
    fn line(&mut self, line: &Value) -> Vec<Act>;
    /// The results of what it asked for, and what the owner said meanwhile.
    fn carry_on(&mut self, results: Vec<(String, String)>, said: &[&Message]) -> Vec<Value>;
    /// In the middle of a reply, so more requests may be on their way.
    fn mid_reply(&self) -> bool;
}

struct Live {
    wire: Box<dyn Wire>,
    stdin: tokio::process::ChildStdin,
    lines: tokio::sync::mpsc::UnboundedReceiver<String>,
    stderr: Arc<Mutex<String>>,
    model: String,
    /// The tools it knows how to use.
    known: HashSet<String>,
    /// What it asked for and Heron is working on.
    asked: Vec<String>,
    /// Requests read but not handed out yet.
    waiting: Vec<Ask>,
    // Dropped last, in this order: the process tree, the process, its folder.
    #[cfg(unix)]
    _tree: Option<cli_llm::KillTreeOnDrop>,
    _child: tokio::process::Child,
    _folder: cli_llm::RemoveTempDirOnDrop,
}

/// Claude Code or Codex leading a turn. One value follows one conversation.
pub struct HarnessLlm {
    harness: Harness,
    /// The same sign-in as a plain model, for calls that have no tools.
    plain: CliLlm,
    live: tokio::sync::Mutex<Option<Live>>,
}

impl HarnessLlm {
    pub fn new(harness: Harness, plain: CliLlm) -> Result<Self> {
        if harness == Harness::Heron || !harness.works_with(plain.spec.id) {
            bail!(harness.unfit(plain.spec.id).unwrap_or_else(|| "Heron's own agent is not a separate harness".into()));
        }
        Ok(HarnessLlm { harness, plain, live: Default::default() })
    }
}

#[async_trait::async_trait]
impl Llm for HarnessLlm {
    async fn chat(&self, req: ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        // A summary, or the last word of a turn that ran out of steps: one answer, no work to lead.
        crate::model_policy::check_client(self)?;
        if req.tools.is_empty() {
            self.live.lock().await.take();
            return self.plain.chat(req, on_delta).await;
        }
        cli_llm::refuses_images(self.plain.spec.id, &req)?;
        let result = self.step(&req, on_delta).await;
        if result.is_err() {
            self.plain.forget_version();
        }
        result
    }

    fn audit_identity(&self) -> (String, String) {
        self.plain.audit_identity()
    }
}

impl HarnessLlm {
    async fn step(&self, req: &ChatRequest, on_delta: DeltaFn<'_>) -> Result<ChatResponse> {
        let model = self.plain.model_for(req).to_string();
        // Taken out for the length of the step: a step that fails or is cancelled leaves no process behind.
        let going = self.live.lock().await.take().filter(|l| l.model == model);
        let mut live = match going {
            Some(mut live) => match live.carry_on(req).await {
                true => live,
                false => {
                    drop(live);
                    self.start(req, &model).await?
                }
            },
            None => self.start(req, &model).await?,
        };
        let (text, asks, usage) = self.read(&mut live, on_delta).await?;
        let tool_calls: Vec<ToolCall> = asks.into_iter().map(unwrapped).collect();
        if text.trim().is_empty() && tool_calls.is_empty() {
            bail!("{} returned no text. It may need a login; run the login command and try again.", self.plain.spec.display_name);
        }
        if !tool_calls.is_empty() {
            live.asked = tool_calls.iter().map(|c| c.id.clone()).collect();
            *self.live.lock().await = Some(live);
        }
        let message = Message { tool_calls, ..Message::assistant(text) };
        Ok(ChatResponse { message, usage, model: if model.is_empty() { self.plain.spec.id.to_string() } else { model } })
    }

    async fn start(&self, req: &ChatRequest, model: &str) -> Result<Live> {
        cli_llm::check_cli_model(model)?;
        let path = self.plain.binary_path()?;
        let dir = cli_llm::make_run_folder()?;
        let folder = cli_llm::RemoveTempDirOnDrop { dir: dir.clone() };
        let sandbox = self.plain.contain(&path, &dir)?;
        self.plain.ensure_version(&path, &dir, sandbox.as_ref()).await?;

        let tools = described(&req.tools);
        let known = tools.iter().map(|t| t.name.clone()).collect();
        let (instructions, prompt, images) = told(&req.messages);
        let opening = Opening { instructions, prompt, images, tools, model: Some(model.to_string()).filter(|m| !m.is_empty()), folder: dir.to_string_lossy().into_owned() };
        let (mut wire, args, env): (Box<dyn Wire>, _, &[(&str, &str)]) = match self.harness {
            Harness::Codex => (Box::new(codex::Codex::new(opening)), codex::args(), &[]),
            _ => {
                let args = claude::args(&opening, &dir)?;
                (Box::new(claude::Claude::new(opening)), args, claude::ENV)
            }
        };
        let mut child = self.plain.spawn(&path, &args, &dir, sandbox.as_ref(), env, true).await?;
        #[cfg(unix)]
        let tree = child.id().map(|pgid| cli_llm::KillTreeOnDrop { pgid });
        let (Some(stdin), Some(stdout), Some(mut err)) = (child.stdin.take(), child.stdout.take(), child.stderr.take()) else { bail!("could not talk to {}", self.harness.name()) };
        let (tx, lines) = tokio::sync::mpsc::unbounded_channel();
        // Read all the time, so that it never waits for Heron with a full pipe. Both end with the process.
        tokio::spawn(async move {
            let mut lines = BufReader::new(stdout).lines();
            while let Ok(Some(line)) = lines.next_line().await {
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        let stderr = Arc::new(Mutex::new(String::new()));
        let kept = stderr.clone();
        tokio::spawn(async move {
            let mut buf = [0u8; 4096];
            while let Ok(n @ 1..) = err.read(&mut buf).await {
                let mut kept = kept.lock().unwrap_or_else(|e| e.into_inner());
                kept.push_str(&String::from_utf8_lossy(&buf[..n]));
                let extra = kept.len().saturating_sub(8_000);
                let cut = (extra..=kept.len()).find(|i| kept.is_char_boundary(*i)).unwrap_or(0);
                kept.drain(..cut);
            }
        });
        let first = wire.open();
        let mut live = Live {
            wire,
            stdin,
            lines,
            stderr,
            model: model.to_string(),
            known,
            asked: vec![],
            waiting: vec![],
            #[cfg(unix)]
            _tree: tree,
            _child: child,
            _folder: folder,
        };
        // One that ended at once is explained by `read`, from what it said.
        let _ = live.send(first).await;
        Ok(live)
    }

    /// Follow the harness until it asks for tools or is finished.
    async fn read(&self, live: &mut Live, on_delta: DeltaFn<'_>) -> Result<(String, Vec<Ask>, Usage)> {
        let quiet = Duration::from_secs(self.plain.timeout_secs.max(10));
        let (mut text, mut usage) = (String::new(), Usage::default());
        loop {
            let ready = !live.waiting.is_empty() && !live.wire.mid_reply();
            let line = match tokio::time::timeout(if ready { TOGETHER } else { quiet }, live.lines.recv()).await {
                Ok(Some(line)) => line,
                Err(_) if ready => return Ok((text, std::mem::take(&mut live.waiting), usage)),
                Err(_) => bail!("{} said nothing for {}s and was stopped. It may be waiting on a login. Run `{}` to check.", self.harness.name(), quiet.as_secs(), self.plain.spec.login_command),
                Ok(None) => {
                    let said = live.stderr.lock().unwrap_or_else(|e| e.into_inner()).trim().to_string();
                    return Err(self.failure(live, if said.is_empty() { "it stopped before it was finished" } else { &said }).await);
                }
            };
            // Anything that is not a message is a note for a person at a terminal.
            let Ok(line) = serde_json::from_str::<Value>(&line) else { continue };
            for act in live.wire.line(&line) {
                match act {
                    Act::Send(v) => {
                        let _ = live.send(vec![v]).await;
                    }
                    Act::Text(t) => {
                        on_delta(&t);
                        text.push_str(&t);
                    }
                    Act::Ask(ask) => live.waiting.push(ask),
                    Act::Usage(u) => {
                        usage.prompt_tokens += u.prompt_tokens;
                        usage.completion_tokens += u.completion_tokens;
                        usage.cache_creation_tokens += u.cache_creation_tokens;
                        usage.cache_read_tokens += u.cache_read_tokens;
                    }
                    Act::Asked if !live.waiting.is_empty() => return Ok((text, std::mem::take(&mut live.waiting), usage)),
                    Act::Asked => {}
                    Act::Done => return Ok((text, vec![], usage)),
                    Act::Failed(said) => return Err(self.failure(live, &said).await),
                }
            }
        }
    }

    /// An error in the words the rest of Heron reads limits and sign-in problems from.
    async fn failure(&self, live: &Live, said: &str) -> anyhow::Error {
        let said = crate::util::truncate_middle(said.trim(), 600);
        if let Ok(path) = self.plain.binary_path() {
            let dir = &live._folder.dir;
            if let Ok(sandbox) = self.plain.contain(&path, dir) {
                if let Some(known) = self.plain.known_failure(&said, None, &path, dir, sandbox.as_ref()).await {
                    return known;
                }
            }
        }
        anyhow!("{} failed: {said}", self.harness.name())
    }
}

impl Live {
    async fn send(&mut self, lines: Vec<Value>) -> std::io::Result<()> {
        let mut out = String::new();
        for line in lines {
            out.push_str(&line.to_string());
            out.push('\n');
        }
        self.stdin.write_all(out.as_bytes()).await?;
        self.stdin.flush().await
    }

    /// Hand over the results of what it asked for. False: this is another conversation, or the process
    /// is gone, and a new one has to be told everything.
    async fn carry_on(&mut self, req: &ChatRequest) -> bool {
        let Some((mut results, said)) = answers(&self.asked, &req.messages) else { return false };
        let new: Vec<Tool> = described(&req.tools).into_iter().filter(|t| !self.known.contains(&t.name)).collect();
        if let Some((_, last)) = results.last_mut().filter(|_| !new.is_empty()) {
            last.push_str(&format!("\n\nMore tools are ready. Use them through {CALL_TOOL}:"));
            for t in &new {
                last.push_str(&format!("\n{}", json!({"name": t.name, "description": t.description, "arguments": t.schema})));
            }
        }
        self.known.extend(new.into_iter().map(|t| t.name));
        self.asked.clear();
        let lines = self.wire.carry_on(results, &said);
        self.send(lines).await.is_ok()
    }
}

/// Results by the id of their call, and what the owner said after them.
type Answers<'a> = (Vec<(String, String)>, Vec<&'a Message>);

/// The results of `asked`, and what the owner said after them. None: `messages` does not go on from there.
fn answers<'a>(asked: &[String], messages: &'a [Message]) -> Option<Answers<'a>> {
    let at = messages.iter().rposition(|m| m.role == "assistant")?;
    let ids = |m: &Message| m.tool_calls.iter().map(|c| c.id.clone()).collect::<Vec<_>>();
    if asked.is_empty() || ids(&messages[at]) != asked {
        return None;
    }
    let after = &messages[at + 1..];
    let mut found: HashMap<&str, &str> = after.iter().filter(|m| m.role == "tool").filter_map(|m| Some((m.tool_call_id.as_deref()?, m.text()))).collect();
    let results = asked.iter().map(|id| Some((id.clone(), found.remove(id.as_str())?.to_string()))).collect::<Option<Vec<_>>>()?;
    let said: Vec<&Message> = after.iter().filter(|m| m.role != "tool").collect();
    said.iter().all(|m| m.role == "user").then_some((results, said))
}

/// The tools a request describes, and [`CALL_TOOL`].
fn described(tools: &[Value]) -> Vec<Tool> {
    let mut all: Vec<Tool> = tools
        .iter()
        .filter_map(|t| {
            let f = &t["function"];
            let schema = if f["parameters"].is_object() { f["parameters"].clone() } else { json!({"type": "object", "properties": {}}) };
            Some(Tool { name: f["name"].as_str()?.to_string(), description: f["description"].as_str().unwrap_or("").to_string(), schema })
        })
        .collect();
    all.push(Tool {
        name: CALL_TOOL.into(),
        description: "Call a tool that is not in your list: one that became ready during this work, or one that load_tools names. Its description says which arguments it takes.".into(),
        schema: json!({"type": "object", "properties": {"name": {"type": "string"}, "arguments": {"type": "object"}}, "required": ["name", "arguments"]}),
    });
    all
}

/// The call Heron runs for what the harness asked.
fn unwrapped(ask: Ask) -> ToolCall {
    let (name, arguments) = match (ask.name.as_str(), ask.arguments["name"].as_str()) {
        (CALL_TOOL, Some(name)) => (name.to_string(), ask.arguments.get("arguments").cloned().unwrap_or_else(|| json!({}))),
        _ => (ask.name, ask.arguments),
    };
    ToolCall { id: ask.id, kind: "function".into(), function: FunctionCall { name, arguments: arguments.to_string() } }
}

/// Heron's instructions, the conversation as one message, and the pictures in it.
fn told(messages: &[Message]) -> (String, String, Vec<&ImagePart>) {
    let (first, rest) = match messages.split_first() {
        Some((m, rest)) if m.role == "system" => (m.text(), rest),
        _ => ("", messages),
    };
    let images = rest.iter().flat_map(|m| &m.images).collect();
    let prompt = match rest.split_last() {
        Some((new, [])) if new.role == "user" => new.text().to_string(),
        Some((new, before)) if new.role == "user" => format!("The conversation so far:\n\n{}The user's new message:\n\n{}", cli_llm::transcript(before), new.text()),
        _ => format!("The conversation so far, with the steps already taken for the user's last message:\n\n{}Go on from there. Do not repeat steps that are done.", cli_llm::transcript(rest)),
    };
    (first.to_string(), prompt, images)
}

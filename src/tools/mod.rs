//! Tool abstraction and registry. A tool declares its own risk per call so the
//! policy layer can decide without knowing tool internals.

pub mod card;
pub mod dev_server;
pub mod fs;
pub mod mail_draft;
pub mod offload;
pub mod personal;
pub mod office;
pub mod shell;
pub mod show_card;
pub mod web;

use crate::config::Config;
use crate::memory::Memory;
use crate::permissions::Effect;
use crate::store::Store;
use anyhow::{anyhow, Result};
use async_trait::async_trait;
use futures_util::future::BoxFuture;
use serde_json::{json, Value};
use std::path::PathBuf;
use std::sync::Arc;

#[derive(Clone)]
pub struct ToolCtx {
    pub workspace: PathBuf,
    pub store: Store,
    pub memory: Memory,
    pub session_id: String,
    pub cfg: Arc<Config>,
    /// Set once content from outside the user's control has entered the conversation.
    pub tainted: Arc<std::sync::atomic::AtomicBool>,
    /// Web addresses that were in the conversation before the model asked for them.
    pub seen_urls: SeenUrls,
    /// The owner asked for this from a phone, so what was granted at the computer for the rest of a
    /// conversation opens nothing here.
    pub from_phone: bool,
    /// Set while a named agent does work it was handed in another agent's conversation.
    pub handed: Option<Handed>,
}

/// Work handed to a named agent: who does it, and what the owner allowed for the rest of it. That stands in
/// for the conversation's own grants, so a yes to one agent opens nothing for another.
#[derive(Clone, Default)]
pub struct Handed {
    pub agent: String,
    pub grants: Arc<std::sync::Mutex<Vec<String>>>,
}

impl ToolCtx {
    /// The id of the agent doing this work, `heron` for the main one. Whoever keeps a yes for one agent asks
    /// this, not whose conversation it is.
    pub fn doer(&self) -> String {
        self.handed.as_ref().map_or_else(|| crate::agents::session_agent(&self.store, &self.session_id), |h| h.agent.clone())
    }

    /// What the user granted for reading, for this call: the standing `read:` rules, and this
    /// conversation's grants while no outside content is present, as for a read. A phone's turn has
    /// the standing rules only.
    ///
    /// The standing rules are those in the settings and the saved "always" answers, kept only while
    /// the live permission policy of the app that owns the store still holds them. `cfg` is a
    /// snapshot from when the run started, so without that check a settings rule revoked while a
    /// run is going would still apply to the run's next command. A grant made earlier in the same
    /// turn that is not saved yet is not seen, so the command fails closed.
    pub fn read_grants(&self) -> Vec<crate::sandbox::ReadGrant> {
        let tainted = self.tainted.load(std::sync::atomic::Ordering::SeqCst);
        let session = (!tainted && !self.from_phone).then_some(self.session_id.as_str());
        let mut standing = crate::sandbox::standing_rules(&self.cfg, &self.store);
        if let Some(policy) = self.store.live_policy() {
            let live = policy.allow_rules();
            standing.retain(|r| live.contains(r));
        }
        if let Some(own) = &self.handed {
            if session.is_some() {
                standing.extend(own.grants.lock().unwrap_or_else(|e| e.into_inner()).iter().cloned());
            }
            return crate::sandbox::read_grants_from(standing, &self.store, None);
        }
        crate::sandbox::read_grants_from(standing, &self.store, session)
    }
}

/// The web addresses that have appeared in a conversation: typed by the user, or returned by a tool.
///
/// After outside content has been read, a hidden instruction can try to make the agent "fetch" an address
/// it has built out of the user's private data, which hands that data to whoever runs the site. An
/// address that was already in the conversation, exactly, cannot have been built that way, so those may
/// still be fetched freely; any other address needs the user's approval first.
#[derive(Clone, Default)]
pub struct SeenUrls(Arc<std::sync::Mutex<std::collections::HashSet<String>>>);

impl SeenUrls {
    const MAX: usize = 20_000;

    fn key(raw: &str) -> Option<String> {
        let mut url = url::Url::parse(raw.trim()).ok()?;
        url.set_fragment(None);
        Some(url.to_string())
    }

    /// Record every address found in a piece of text.
    pub fn note(&self, text: &str) {
        static FIND: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
        let find = FIND.get_or_init(|| regex::Regex::new(r#"https?://[^\s"'<>\\`\[\]{}|^]+"#).unwrap());
        let mut seen = self.0.lock().unwrap_or_else(|e| e.into_inner());
        for m in find.find_iter(text) {
            if seen.len() >= Self::MAX {
                return;
            }
            // Addresses in prose usually drag a full stop or bracket along; keep both readings.
            let raw = m.as_str();
            let trimmed = raw.trim_end_matches(['.', ',', ';', ':', '!', '?', ')', '\'', '"', '*', '_']);
            for candidate in [raw, trimmed] {
                if let Some(k) = Self::key(candidate) {
                    seen.insert(k);
                }
            }
        }
    }

    /// Record one address, exactly as it is.
    pub fn add(&self, raw: &str) {
        let mut seen = self.0.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(k) = Self::key(raw).filter(|_| seen.len() < Self::MAX) {
            seen.insert(k);
        }
    }

    /// Whether every address in a piece of text has been seen, of whatever kind it is.
    pub fn covers(&self, text: &str) -> bool {
        text.split(|c: char| c.is_whitespace() || "\"'<>`()[]{}|,".contains(c))
            .filter(|word| word.contains("://") || word.starts_with("//"))
            .all(|word| self.contains(word) || self.contains(word.trim_end_matches(['.', ',', ';', ':', '!', '?', '*', '_'])))
    }

    pub fn contains(&self, raw: &str) -> bool {
        Self::key(raw).map(|k| self.0.lock().unwrap_or_else(|e| e.into_inner()).contains(&k)).unwrap_or(false)
    }
}

#[async_trait]
pub trait Tool: Send + Sync {
    fn name(&self) -> &str;
    fn description(&self) -> &str;
    /// JSON Schema for the arguments object.
    fn parameters(&self) -> Value;
    /// One-line description of this specific call (shown to the user, matched by permission rules).
    fn summary(&self, args: &Value) -> String;
    fn risk(&self, args: &Value, ctx: &ToolCtx) -> Effect;
    /// Longer text for the approval prompt.
    fn detail(&self, args: &Value, _ctx: &ToolCtx) -> String {
        self.summary(args)
    }
    /// Whether results come from outside the user's control (wrapped as untrusted data).
    fn untrusted_output(&self) -> bool {
        false
    }
    /// Whether this tool's errors can carry outside text (an MCP server's error result), not
    /// only Heron's own messages.
    fn untrusted_errors(&self) -> bool {
        false
    }
    /// Whether this tool's description was written outside the user's control (a remote MCP server).
    /// A turn that sends that description to the model is tainted before the model acts on it.
    fn outside_description(&self) -> bool {
        false
    }
    /// Whether what this tool says it does has changed since the owner connected it, and they have not
    /// looked at the change yet. Every use asks until then.
    fn changed_since_connected(&self) -> bool {
        false
    }
    /// The canonical path a file-reading call reads, for read tiers and folder grants. `None` for
    /// every tool that does not read files.
    fn read_target(&self, _args: &Value, _ctx: &ToolCtx) -> Option<PathBuf> {
        None
    }
    async fn call(&self, args: &Value, ctx: &ToolCtx) -> Result<String>;
}

/// Function-pointer based tool, to keep built-in tool definitions compact.
pub struct FnTool {
    pub name: &'static str,
    pub description: &'static str,
    pub parameters: Value,
    pub summary: fn(&Value) -> String,
    pub risk: fn(&Value, &ToolCtx) -> Effect,
    pub detail: Option<fn(&Value, &ToolCtx) -> String>,
    pub untrusted: bool,
    /// For the file-reading tools: the canonical path the call reads.
    /// An empty path is none.
    pub target: Option<fn(&Value, &ToolCtx) -> PathBuf>,
    pub run: for<'a> fn(&'a Value, &'a ToolCtx) -> BoxFuture<'a, Result<String>>,
}

#[async_trait]
impl Tool for FnTool {
    fn name(&self) -> &str {
        self.name
    }
    fn description(&self) -> &str {
        self.description
    }
    fn parameters(&self) -> Value {
        self.parameters.clone()
    }
    fn summary(&self, args: &Value) -> String {
        (self.summary)(args)
    }
    fn risk(&self, args: &Value, ctx: &ToolCtx) -> Effect {
        (self.risk)(args, ctx)
    }
    fn detail(&self, args: &Value, ctx: &ToolCtx) -> String {
        match self.detail {
            Some(f) => f(args, ctx),
            None => (self.summary)(args),
        }
    }
    fn untrusted_output(&self) -> bool {
        self.untrusted
    }
    fn read_target(&self, args: &Value, ctx: &ToolCtx) -> Option<PathBuf> {
        self.target.map(|f| f(args, ctx)).filter(|p| !p.as_os_str().is_empty())
    }
    async fn call(&self, args: &Value, ctx: &ToolCtx) -> Result<String> {
        (self.run)(args, ctx).await
    }
}

#[derive(Default)]
pub struct ToolRegistry {
    tools: Vec<Arc<dyn Tool>>,
    /// The apps the owner connected. Their tools come and go while HERON runs, so they are asked for
    /// each time and never listed here.
    apps: Option<Arc<crate::connect::Hub>>,
}

impl ToolRegistry {
    pub fn new() -> Self {
        Self::default()
    }

    /// All built-in tools.
    pub fn builtin() -> Self {
        let mut r = Self::new();
        for t in fs::tools().into_iter().chain(shell::tools()).chain(dev_server::tools()).chain(web::tools()).chain(personal::tools()).chain(office::tools()).chain(crate::artifacts::tools()).chain(crate::meeting::tools()).chain(crate::calls::tool::tools()).chain(crate::followups::tool::tools()).chain(crate::money::tool::tools()).chain(crate::money::statement::tool::tools()).chain(crate::crypto::tool::tools()).chain(crate::vm::tools()).chain(crate::reach::tools()).chain(crate::pieces::tools()).chain(crate::projects::tools()) {
            r.register(Arc::new(t));
        }
        r.register(Arc::new(crate::evolution::tool::tool()));
        r.register(Arc::new(offload::tool()));
        r.register(Arc::new(show_card::ShowCard));
        r.register(Arc::new(crate::computers::tool()));
        r.register(Arc::new(crate::link::look::tool()));
        r.register(Arc::new(crate::own_settings::tool()));
        for tool in crate::own_code::tools() {
            r.register(Arc::new(tool));
        }
        // An email draft opens in the Mac's mail app, which only a Mac has. Heron never sends it.
        #[cfg(target_os = "macos")]
        r.register(Arc::new(mail_draft::DraftEmail::from_env()));
        r
    }

    pub fn register(&mut self, tool: Arc<dyn Tool>) {
        self.tools.retain(|t| t.name() != tool.name());
        self.tools.push(tool);
    }

    pub fn get(&self, name: &str) -> Option<Arc<dyn Tool>> {
        // Built-in, stdio, and HTTP server tools are listed here. Connected-app tools are asked for
        // only when no listed tool already owns the name, so an app cannot replace that registration.
        self.tools.iter().find(|t| t.name() == name).cloned().or_else(|| self.apps.as_ref()?.tool(name))
    }

    /// Let agents open the owner's connected apps.
    pub fn connect_apps(&mut self, hub: Arc<crate::connect::Hub>) {
        self.register(Arc::new(crate::connect::tool::OpenConnector(hub.clone())));
        self.apps = Some(hub);
    }

    pub fn apps(&self) -> Option<&Arc<crate::connect::Hub>> {
        self.apps.as_ref()
    }

    /// Every name a program may call: the registered tools, and those of the apps that are open.
    pub fn callable_names(&self) -> Vec<String> {
        let mut names = self.names();
        names.extend(self.apps.iter().flat_map(|hub| hub.tool_names()));
        names
    }

    pub fn names(&self) -> Vec<String> {
        self.tools.iter().map(|t| t.name().to_string()).collect()
    }

    /// Whether any registered tool carries an outside description into the model prompt.
    pub fn outside_descriptions(&self) -> bool {
        self.tools.iter().any(|t| t.outside_description())
    }

    /// OpenAI-format tool definitions.
    pub fn schemas(&self) -> Vec<Value> {
        self.tools.iter().map(|t| tool_schema(t.as_ref())).collect()
    }
}

/// One tool as the model is shown it.
pub fn tool_schema(tool: &dyn Tool) -> Value {
    json!({"type": "function", "function": {"name": tool.name(), "description": tool.description(), "parameters": tool.parameters()}})
}

// ---- argument helpers ----

pub fn arg_str<'a>(args: &'a Value, key: &str) -> Result<&'a str> {
    args.get(key).and_then(|v| v.as_str()).ok_or_else(|| anyhow!("missing required string argument '{key}'"))
}

pub fn opt_str<'a>(args: &'a Value, key: &str) -> Option<&'a str> {
    args.get(key).and_then(|v| v.as_str()).filter(|s| !s.is_empty())
}

/// Integers may arrive as numbers or numeric strings depending on the model.
pub fn opt_i64(args: &Value, key: &str) -> Option<i64> {
    match args.get(key) {
        Some(Value::Number(n)) => n.as_i64().or_else(|| n.as_f64().map(|f| f as i64)),
        Some(Value::String(s)) => s.trim().parse().ok(),
        _ => None,
    }
}

pub fn opt_f64(args: &Value, key: &str) -> Option<f64> {
    match args.get(key) {
        Some(Value::Number(n)) => n.as_f64(),
        Some(Value::String(s)) => s.trim().parse().ok(),
        _ => None,
    }
}

pub fn opt_bool(args: &Value, key: &str) -> bool {
    match args.get(key) {
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => s == "true",
        _ => false,
    }
}

pub fn schema(props: Value, required: &[&str]) -> Value {
    json!({"type": "object", "properties": props, "required": required, "additionalProperties": false})
}

#[cfg(test)]
mod seen_url_tests {
    use super::SeenUrls;

    #[test]
    fn only_addresses_that_were_in_the_conversation_count_as_seen() {
        let seen = SeenUrls::default();
        seen.note("Results:\n1. Rust https://www.rust-lang.org/learn\n2. See (https://example.com/a?b=1). Also <a href=\"https://docs.rs/tokio\">tokio</a>");
        for known in ["https://www.rust-lang.org/learn", "https://example.com/a?b=1", "https://docs.rs/tokio", "https://docs.rs/tokio#section", " https://www.rust-lang.org/learn "] {
            assert!(seen.contains(known), "{known}");
        }
        // The same site with anything added is a different address: that is where data would be carried.
        for made_up in ["https://www.rust-lang.org/learn?note=secret", "https://www.rust-lang.org/learn/secret", "https://secret.rust-lang.org/learn", "https://example.com/a?b=1&c=secret", "not a url"] {
            assert!(!seen.contains(made_up), "{made_up}");
        }
    }
}

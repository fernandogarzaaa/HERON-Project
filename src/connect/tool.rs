//! `open_connector`: how an agent starts using an app the owner connected.
//!
//! An app's tools are not offered to the model until it opens the app. That keeps their descriptions,
//! which the service wrote, out of every other conversation, and costs one short tool instead of
//! dozens. The result of opening is outside text, so the conversation is marked from there on.

use super::Hub;
use crate::llm::Message;
use crate::permissions::Effect;
use crate::tools::{arg_str, schema, Tool, ToolCtx};
use anyhow::{bail, Result};
use async_trait::async_trait;
use serde_json::{json, Value};
use std::collections::{BTreeMap, HashSet};
use std::sync::Arc;

pub const NAME: &str = "open_connector";
/// An app with more tools than this shows their names first, and the model picks.
const ALL_AT_ONCE: usize = 20;

pub struct OpenConnector(pub Arc<Hub>);

fn picked(args: &Value) -> HashSet<String> {
    args.get("tools").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).map(str::to_string).collect()
}

/// The apps this conversation has opened, each with the tools it picked. Empty means all of them.
pub fn opened(hub: &Hub, messages: &[Message]) -> BTreeMap<String, HashSet<String>> {
    let mut out: BTreeMap<String, HashSet<String>> = BTreeMap::new();
    for call in messages.iter().flat_map(|m| &m.tool_calls).filter(|c| c.function.name == NAME) {
        let args: Value = serde_json::from_str(&call.function.arguments).unwrap_or(Value::Null);
        if let Some(app) = args.get("app").and_then(Value::as_str).and_then(|name| hub.named(name)).filter(|app| app.enabled) {
            let (asked, tools) = (picked(&args), hub.notes_of(&app.id).unwrap_or_default());
            // Before the app is open there is nothing to check the names against, and nothing to offer.
            let known: HashSet<String> = if tools.is_empty() { asked.clone() } else { asked.iter().filter(|a| tools.iter().any(|t| t.name == **a || t.full_name == **a)).cloned().collect() };
            if known.is_empty() && !asked.is_empty() {
                continue; // it was told that there are no such tools
            }
            // An app that was opened whole keeps all its tools when some are named later.
            if tools.len() <= ALL_AT_ONCE && out.get(&app.id).is_some_and(HashSet::is_empty) {
                continue;
            }
            let chosen = out.entry(app.id).or_default();
            if asked.is_empty() && tools.len() <= ALL_AT_ONCE {
                chosen.clear(); // opened whole, as the answer said
            }
            chosen.extend(known);
        }
    }
    out
}

/// The tools those choices offer the model. A large app that was opened without a choice offers none:
/// its list of names is already in the conversation.
pub fn offered(hub: &Hub, opened: &BTreeMap<String, HashSet<String>>) -> Vec<Arc<dyn Tool>> {
    opened
        .iter()
        .flat_map(|(id, only)| {
            let tools = hub.tools_of(id, only);
            if only.is_empty() && tools.len() > ALL_AT_ONCE { vec![] } else { tools }
        })
        .collect()
}

#[async_trait]
impl Tool for OpenConnector {
    fn name(&self) -> &str {
        NAME
    }
    fn description(&self) -> &str {
        "Use an app the user connected, such as Notion, Linear or GitHub. Give its name to make its tools available; an app with many tools first lists them, and you call this again with the ones you need in `tools`."
    }
    fn parameters(&self) -> Value {
        schema(json!({"app": {"type": "string", "description": "Name of the connected app"}, "tools": {"type": "array", "items": {"type": "string"}, "description": "Only these tools, for an app with many"}}), &["app"])
    }
    fn summary(&self, args: &Value) -> String {
        crate::util::preview(args.get("app").and_then(Value::as_str).unwrap_or(""), 60)
    }
    /// The app is one the owner connected, and it is told nothing from the conversation: HERON says
    /// hello and asks for the list of tools.
    fn risk(&self, _args: &Value, _ctx: &ToolCtx) -> Effect {
        Effect::LocalRead
    }
    fn untrusted_output(&self) -> bool {
        true
    }
    async fn call(&self, args: &Value, ctx: &ToolCtx) -> Result<String> {
        // A room is shared with other people. The owner's accounts are not.
        if ctx.store.session_origin(&ctx.session_id).as_deref() == Some("channel") {
            bail!("connected apps are not available in a shared room");
        }
        let wanted = arg_str(args, "app")?;
        let Some(app) = self.0.named(wanted) else {
            let ready: Vec<String> = self.0.ready().iter().map(|a| a.full_name()).collect();
            let known = super::catalog::CATALOG.iter().find(|e| e.id.eq_ignore_ascii_case(wanted.trim()) || e.name.eq_ignore_ascii_case(wanted.trim()));
            bail!(
                "{} is not connected. {} Connected now: {}.",
                known.map_or("that app", |e| e.name),
                if known.is_some() { "The user can connect it under Plugins; tell them so." } else { "The user can look for it, or add it by its address, under Plugins." },
                if ready.is_empty() { "none".into() } else { ready.join(", ") }
            );
        };
        let app = match self.0.open(&app.id).await {
            Ok(app) => app,
            // Only HERON's own words here: the service's would arrive as if they were ours.
            Err(_) if !app.enabled => bail!("{} is switched off. The user can switch it on under Plugins.", app.name),
            Err(_) if self.0.is_signed_out(&app.id) => bail!("{} needs the user to sign in again, under Plugins.", app.name),
            Err(_) => bail!("{} could not be opened just now. Try again later.", app.name),
        };
        let (surface, agent) = crate::egress::context(&ctx.store, &ctx.session_id);
        let host = crate::egress::host_from_target(&app.endpoint);
        crate::egress::record(&ctx.store, crate::egress::Note { host: &host, surface: &surface, agent: &agent, session_id: &ctx.session_id, bytes: 0, allowed: true, approval_id: "" });
        if self.0.changed(&app.id).is_some() {
            bail!("Review the changed tools for {} under Plugins before using this app.", app.name);
        }
        let notes = self.0.notes_of(&app.id).unwrap_or_default();
        if notes.is_empty() {
            bail!("{} offered no supported tools. Check the connection under Plugins.", app.name);
        }
        let only = picked(args);
        if only.is_empty() && notes.len() > ALL_AT_ONCE {
            let list: Vec<String> = notes.iter().map(|n| format!("- {}: {}", n.name, crate::util::preview(&n.about, 90))).collect();
            return Ok(format!("{} has {} tools. Call open_connector again with the few you need in `tools`.\n{}", app.name, notes.len(), list.join("\n")));
        }
        let given: Vec<String> = self.0.tools_of(&app.id, &only).iter().map(|t| t.name().to_string()).collect();
        if given.is_empty() {
            bail!("{} has no tools by those names. Open it without `tools` to see the list.", app.name);
        }
        Ok(format!("{} is open. You can now call: {}", app.name, given.join(", ")))
    }
}

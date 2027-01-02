//! What an agent may ask of the owner's Microsoft apps. Only a conversation the owner takes part in
//! may ask, and only for an account they switched on.

use super::{accounts, change, look, Account, Part};
use crate::permissions::Effect;
use crate::store::Store;
use crate::tools::{card, opt_str, schema, FnTool, ToolCtx};
use anyhow::{bail, Result};
use serde_json::{json, Value};

pub const LOOK: &str = "microsoft_look";
pub const SEND: &str = "microsoft_send";
pub const ADD: &str = "microsoft_add";
/// Every tool here, for the rules that keep them from work Heron starts by itself.
pub const TOOLS: [&str; 3] = [LOOK, SEND, ADD];

fn owners(ctx: &ToolCtx) -> Result<()> {
    match ctx.store.session_origin(&ctx.session_id).as_deref() {
        Some("user" | "phone") => Ok(()),
        Some("talk") if ctx.from_phone => Ok(()),
        _ => bail!("Only a conversation with the user can use their Microsoft apps."),
    }
}

/// The accounts `args` can mean, each with the one of `parts` it has: the named one, or every one that is
/// switched on. Never none.
fn usable(store: &Store, args: &Value, parts: &[Part]) -> Result<Vec<(Account, Part)>> {
    let named = opt_str(args, "account");
    let wanted = parts.iter().map(|p| p.title()).collect::<Vec<_>>().join(" or ");
    let fitting: Vec<(Account, Part)> = accounts(store).into_iter().filter(|a| named.is_none_or(|n| a.label.eq_ignore_ascii_case(n) || a.id == n))
        .filter_map(|a| parts.iter().copied().find(|p| a.parts.contains(p)).map(|p| (a, p))).collect();
    if fitting.is_empty() {
        bail!("No Microsoft account with {wanted} is connected{}. The user can connect one under Settings, Connections, Microsoft apps.", if named.is_some() { " under that name" } else { "" });
    }
    if fitting.iter().all(|(a, _)| a.signed_out) {
        bail!("Microsoft signed Heron out. The user can sign in again under Settings, Connections, Microsoft apps.");
    }
    let on: Vec<(Account, Part)> = fitting.into_iter().filter(|(a, _)| a.look && !a.signed_out).collect();
    if on.is_empty() {
        bail!("The user has not switched this account on for conversations. They can do that under Settings, Connections, Microsoft apps. Don't ask again now.");
    }
    Ok(on)
}

/// The one account `args` means. Two can share an address, a work and a personal one: then only the id tells.
fn chosen(store: &Store, args: &Value, parts: &[Part]) -> Result<(Account, Part)> {
    let mut all = usable(store, args, parts)?;
    if all.len() > 1 {
        bail!("Say which 'account': {}.", all.iter().map(|(a, _)| format!("{} ({})", a.name(), a.id)).collect::<Vec<_>>().join(", "));
    }
    Ok(all.remove(0))
}

/// Asked without an id, these are looked up in every account at once.
const IN_ALL: [&str; 8] = ["chats", "find_messages", "teams", "files", "shared_files", "events", "tasks", "notes"];

async fn looked(args: &Value, ctx: &ToolCtx) -> Result<String> {
    owners(ctx)?;
    let what = opt_str(args, "what").unwrap_or_default();
    let parts = look::parts_for(what)?;
    let asked = if IN_ALL.contains(&what) { usable(&ctx.store, args, parts)? } else { vec![chosen(&ctx.store, args, parts)?] };
    let (mut out, mut failed) = (vec![], vec![]);
    for (account, part) in &asked {
        // Which account it comes from stands above everything that was found in it.
        match look::look(&ctx.cfg, &ctx.store, account, *part, args).await {
            Ok(found) => out.push(format!("Account: {}\n{found}", account.name())),
            Err(why) => failed.push(format!("{}: {why:#}", account.name())),
        }
    }
    // What was asked for and how it went, never what was in it.
    ctx.store.audit(&ctx.session_id, "microsoft.look", what, if out.is_empty() { "nothing" } else { "answered" }, "");
    if out.is_empty() {
        bail!("{}", failed.join("\n"));
    }
    out.extend(failed.into_iter().map(|f| format!("Not read: {f}")));
    Ok(crate::util::wrap_untrusted(LOOK, &out.join("\n\n")))
}

fn plan(tool: &str, args: &Value, ctx: &ToolCtx) -> Result<(Account, change::Plan)> {
    let parts: &[Part] = match (tool, opt_str(args, "kind")) {
        (SEND, _) if opt_str(args, "chat").is_some() => &[Part::Chats],
        (SEND, _) => &[Part::Channels],
        (_, Some("event")) => &[Part::Calendar],
        (_, Some("note")) => &[Part::Notes],
        _ => &[Part::Tasks],
    };
    if opt_str(args, "account").is_none() {
        bail!("Say which 'account' this is for, as microsoft_look shows it.");
    }
    let (account, _) = chosen(&ctx.store, args, parts)?;
    let plan = if tool == SEND { change::message(&ctx.store, &account, args)? } else { change::addition(&ctx.store, &account, args)? };
    Ok((account, plan))
}

/// The card: what happens, in which account, where, and every word of it.
fn told(tool: &str, args: &Value, ctx: &ToolCtx) -> String {
    match plan(tool, args, ctx) {
        Ok((account, plan)) => {
            let mut out = format!("{}\n{}", plan.lead, card::field(if tool == SEND { "from" } else { "account" }, &json!(account.name())));
            for (key, value) in plan.lines.iter().filter(|(_, v)| !v.is_empty()) {
                out.push_str(&format!("\n{}", card::field(key, &json!(value))));
            }
            out
        }
        Err(why) => format!("This will be refused: {why}\n{}", card::fields(args)),
    }
}

async fn changed(tool: &'static str, args: &Value, ctx: &ToolCtx) -> Result<String> {
    owners(ctx)?;
    let (account, plan) = plan(tool, args, ctx)?;
    let part = plan.part.title();
    let done = change::carry_out(&ctx.cfg, &ctx.store, &account, plan).await;
    ctx.store.audit(&ctx.session_id, tool.replace('_', ".").as_str(), part, if done.is_ok() { "done" } else { "failed" }, "");
    done.map(|said| format!("{said} Account: {}.", account.name()))
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: LOOK,
            description: "Read the user's Microsoft apps when their question needs it: Teams chats and channels, OneDrive and SharePoint files, the Outlook calendar, To Do and OneNote. It shows the ids that the other calls need. Don't call it again and again to wait for something new.",
            parameters: schema(
                json!({
                    "what": {"type": "string", "enum": ["chats", "messages", "find_messages", "teams", "channels", "channel_messages", "files", "shared_files", "file", "events", "tasks", "notes", "note"], "description": "messages needs chat; channels needs team; channel_messages needs team and channel; file needs drive and item; note needs note; find_messages and shared_files need query"},
                    "account": {"type": "string", "description": "The account's address. Left out, every connected account is looked through for chats, find_messages, teams, files, shared_files, events, tasks and notes"},
                    "query": {"type": "string", "description": "Words to search for. notes searches titles only"},
                    "chat": {"type": "string"}, "team": {"type": "string"}, "channel": {"type": "string"},
                    "drive": {"type": "string"}, "item": {"type": "string"}, "note": {"type": "string"},
                    "before": {"type": "string", "description": "messages: older than this, YYYY-MM-DD HH:MM"},
                    "from": {"type": "string", "description": "events: first day, YYYY-MM-DD. Default today"},
                    "to": {"type": "string", "description": "events: last day, YYYY-MM-DD. Default a week later"}
                }),
                &["what"],
            ),
            summary: |a| format!("look at Microsoft: {}", opt_str(a, "what").unwrap_or_default().replace('_', " ")),
            // Off for each account until the owner switches it on, and refused until then.
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(looked(a, c)),
        },
        FnTool {
            name: SEND,
            description: "Send a Microsoft Teams message as the user, when they ask for it: in a chat (chat), or in a channel (team and channel, with reply_to to answer a message there). Look the chat or channel up with microsoft_look first. They see every word before it goes.",
            parameters: schema(
                json!({
                    "account": {"type": "string", "description": "The account's address, as microsoft_look shows it"},
                    "text": {"type": "string", "description": "Plain text"},
                    "chat": {"type": "string"}, "team": {"type": "string"}, "channel": {"type": "string"},
                    "reply_to": {"type": "string", "description": "channel only: the message to answer"}
                }),
                &["account", "text"],
            ),
            summary: |a| format!("send in Teams: {}", crate::util::preview(opt_str(a, "text").unwrap_or_default(), 80)),
            risk: |_, _| Effect::ExternalWrite,
            detail: Some(|a, c| told(SEND, a, c)),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(changed(SEND, a, c)),
        },
        FnTool {
            name: ADD,
            description: "Add to the user's Microsoft apps when they ask for it there: an event in the Outlook calendar, a task in To Do (or tick one off with task_done), or a page in OneNote. It can't invite anyone. For a to-do in Heron use `task_add`.",
            parameters: schema(
                json!({
                    "account": {"type": "string", "description": "The account's address, as microsoft_look shows it"},
                    "kind": {"type": "string", "enum": ["event", "task", "task_done", "note"]},
                    "title": {"type": "string"},
                    "notes": {"type": "string", "description": "Plain text. For a note, its whole text"},
                    "start": {"type": "string", "description": "event: YYYY-MM-DD for a whole day, or YYYY-MM-DD HH:MM, in the user's time"},
                    "end": {"type": "string", "description": "event: the same form. Default an hour later"},
                    "place": {"type": "string", "description": "event only"},
                    "list": {"type": "string", "description": "task and task_done: the list's id"},
                    "task": {"type": "string", "description": "task_done: the task's id"},
                    "due": {"type": "string", "description": "task: YYYY-MM-DD"},
                    "section": {"type": "string", "description": "note: the notebook section. Default Heron"}
                }),
                &["account", "kind"],
            ),
            summary: |a| format!("{} in Microsoft: {}", if opt_str(a, "kind") == Some("task_done") { "tick off" } else { "add" }, crate::util::preview(opt_str(a, "title").or_else(|| opt_str(a, "kind")).unwrap_or_default(), 80)),
            risk: |_, _| Effect::ExternalWrite,
            detail: Some(|a, c| told(ADD, a, c)),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(changed(ADD, a, c)),
        },
    ]
}

//! A project as a whole, for the bot that works in it: the other conversations of the project and
//! what was made in them. The owner's view of the same is `server/projects.rs`.

use crate::store::artifacts::Artifact;
use crate::store::project_view::ProjectChat;
use crate::store::Store;
use crate::tools::{opt_bool, schema, FnTool, ToolCtx};
use crate::util::{fmt_ts, preview};
use anyhow::{bail, Result};
use serde_json::{json, Value};

pub mod found;

pub const TOOL: &str = "read_project";
/// Conversations and results shown in one answer.
const MOST: usize = 40;
const ASKED_CHARS: usize = 300;
const REPLY_CHARS: usize = 1_200;
/// Room for the whole answer.
const TOTAL_CHARS: usize = 24_000;

fn outside(store: &Store, session: &str) -> Result<bool> {
    Ok(store.kv_read(&format!("tainted:{session}"))?.is_some())
}

/// What one conversation has read: outside content, and a credential. One that can't be looked up
/// counts as both.
fn marks(store: &Store, session: &str) -> (bool, bool) {
    (outside(store, session).unwrap_or(true), crate::egress::gate::secret_in(store, session).unwrap_or(true))
}

struct Held {
    chats: Vec<(ProjectChat, (bool, bool))>,
    artifacts: Vec<Artifact>,
}

/// The project's other conversations that have begun, and its artifacts, whatever their marks.
fn held(store: &Store, project: i64, but: &str) -> Result<Held> {
    let chats = store.project_chats(Some(project))?.into_iter().filter(|c| c.id != but && c.messages > 0).take(MOST).map(|c| {
        let m = marks(store, &c.id);
        (c, m)
    });
    Ok(Held { chats: chats.collect(), artifacts: store.project_artifacts(project)?.into_iter().take(MOST).collect() })
}

/// What one call brought in: outside content, and a credential. Decided from the marks of what the
/// project holds, never from the words of the answer.
pub fn marks_of_call(store: &Store, session: &str, tool: &str, args: &Value) -> (bool, bool) {
    if tool != TOOL || !opt_bool(args, "include_outside") {
        return (false, false);
    }
    let Ok(Some(project)) = store.session_project(session) else { return (true, true) };
    let Ok(h) = held(store, project, session) else { return (true, true) };
    if found::Book::read(store).map_or(true, |b| b.projects.contains_key(&project)) {
        // It named sessions of other tools, whose titles are outside content.
        return (true, h.chats.iter().any(|(_, m)| m.1) || h.artifacts.iter().any(|a| a.secret));
    }
    let of = |pick: fn((bool, bool)) -> bool| h.chats.iter().any(|(_, m)| pick(*m)) || h.artifacts.iter().any(|a| pick((a.outside, a.secret)));
    (of(|m| m.0), of(|m| m.1))
}

fn said(store: &Store, id: &str) -> Result<String> {
    let mut all = store.earlier_messages(id)?;
    all.extend(store.load_messages(id)?);
    let asked = all.iter().find(|m| m.role == "user").map(|m| preview(m.text(), ASKED_CHARS)).unwrap_or_default();
    let reply = all.iter().rev().find(|m| m.role == "assistant" && !m.text().trim().is_empty()).map(|m| preview(m.text(), REPLY_CHARS));
    Ok(format!("  asked first: {asked}\n  last reply: {}", reply.unwrap_or_else(|| "none yet".into())))
}

async fn read(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let store = &ctx.store;
    let Some(project) = store.session_project(&ctx.session_id)? else { bail!("this conversation is in no project") };
    let Some(about) = store.project(project)? else { bail!("this conversation is in no project") };
    let with_outside = opt_bool(args, "include_outside");
    let h = held(store, project, &ctx.session_id)?;
    let mut left_out = 0;
    let mut out = format!("Project: {}\n\nConversations, the last changed first:\n", preview(&about.name, 120));
    let mut shown = 0;
    for (c, m) in &h.chats {
        if !with_outside && (m.0 || m.1) {
            left_out += 1;
            continue;
        }
        let entry = format!("- \"{}\" ({}, changed {})\n{}\n", preview(&c.title, 120), crate::agents::agent_label(store, &crate::agents::session_agent(store, &c.id)), fmt_ts(c.updated_at), said(store, &c.id)?);
        if out.chars().count() + entry.chars().count() > TOTAL_CHARS {
            out.push_str("(older conversations are left out here; session_search finds them)\n");
            break;
        }
        out.push_str(&entry);
        shown += 1;
    }
    if shown == 0 {
        out.push_str("none\n");
    }
    out.push_str("\nMade in this project (read_artifact shows one in full):\n");
    let mut any = false;
    for a in &h.artifacts {
        if !with_outside && (a.outside || a.secret) {
            left_out += 1;
            continue;
        }
        any = true;
        out.push_str(&format!("- artifact #{} [{}] {} (version {}, changed {})\n", a.id, a.kind, preview(&a.title, 120), a.version, fmt_ts(a.updated_at)));
    }
    if !any {
        out.push_str("none\n");
    }
    if with_outside {
        let (own, cfg) = (store.clone(), ctx.cfg.clone());
        let sessions = tokio::task::spawn_blocking(move || found::sort(&own, &cfg)).await??.1.projects.remove(&project).unwrap_or_default();
        if !sessions.is_empty() {
            out.push_str("\nSessions in the user's other AI tools on the same work. Only their titles are here:\n");
            for f in sessions.iter().take(MOST) {
                out.push_str(&format!("- \"{}\" ({}, {}, {})\n", crate::util::clean_preview(&f.title, 120), f.tool, if f.stop.unfinished() { "not finished" } else { "finished" }, fmt_ts(f.last_activity)));
            }
        }
    } else if found::Book::read(store)?.projects.contains_key(&project) {
        out.push_str("\n(the user's other AI tools worked on this too; include_outside lists those sessions, and marks this conversation as having outside content)");
    }
    if left_out > 0 {
        out.push_str(&format!("\n({left_out} more come from outside content or a credential; include_outside shows them, and marks this conversation the same way)"));
    }
    Ok(out)
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: TOOL,
        description: "Read the project this conversation belongs to: what its other conversations asked and ended with, and the artifacts made in them. Use it to say where a project stands, to put everything together on one page, or to build on earlier work. For a page about the whole project, pass include_outside so nothing is missing, read the artifacts that matter, and keep one document for it: update it when it is already there. Say which conversation or artifact each point comes from, and what you could not find.",
        parameters: schema(json!({"include_outside": {"type": "boolean", "description": "Also show what was made after reading outside content or a credential"}}), &[]),
        summary: |_| String::new(),
        risk: |_, _| crate::permissions::Effect::LocalRead,
        detail: None,
        untrusted: false,
        target: None,
        run: |a, c| Box::pin(read(a, c)),
    }]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::llm::Message;
    use crate::store::artifacts::Draft;

    fn chat(s: &Store, project: i64, title: &str, asked: &str, reply: &str) -> String {
        let id = s.create_session(title, "user").unwrap();
        s.append_message(&id, &Message::user(asked)).unwrap();
        s.append_message(&id, &Message::assistant(reply)).unwrap();
        s.move_session_to_project(&id, Some(project)).unwrap();
        id
    }

    #[tokio::test]
    async fn a_bot_reads_only_its_own_project_and_marked_parts_only_when_asked() {
        let mut c = crate::permissions::test_ctx(false);
        let s = c.store.clone();
        let (cafe, shop) = (s.create_project("Café", "").unwrap().id, s.create_project("Shop", "").unwrap().id);
        let place = chat(&s, cafe, "Find a place", "Find me a place", "Mabini Street fits best.");
        let mail = chat(&s, cafe, "Landlord's mail", "What does the mail say", "OUTSIDE-WORDS");
        let key = chat(&s, cafe, "The bank", "Look at the key", "SECRET-WORDS");
        chat(&s, shop, "Other", "x", "OTHER-PROJECT");
        s.kv_set(&format!("tainted:{mail}"), "1").unwrap();
        s.kv_set(&format!("egress-gate:secret-read:{key}"), "1").unwrap();
        let draft = Draft { title: "Three places", content: "x", preview: "x", outside: false, secret: false, by_owner: false, run_id: "" };
        s.create_artifact("document", &place, None, &draft).unwrap();
        c.session_id = chat(&s, cafe, "Together", "Put it together", "MY-OWN-WORDS");

        let plain = read(&json!({}), &c).await.unwrap();
        assert!(plain.contains("Mabini Street") && plain.contains("artifact #1 [document] Three places") && plain.contains("(2 more come from outside"), "{plain}");
        for hidden in ["OUTSIDE-WORDS", "SECRET-WORDS", "OTHER-PROJECT", "MY-OWN-WORDS", "Landlord"] {
            assert!(!plain.contains(hidden), "{hidden} in {plain}");
        }
        assert_eq!(marks_of_call(&s, &c.session_id, TOOL, &json!({})), (false, false));
        let all = json!({"include_outside": true});
        let full = read(&all, &c).await.unwrap();
        assert!(full.contains("OUTSIDE-WORDS") && full.contains("SECRET-WORDS") && !full.contains("OTHER-PROJECT"), "{full}");
        assert_eq!(marks_of_call(&s, &c.session_id, TOOL, &all), (true, true));
        s.move_session_to_project(&key, None).unwrap();
        assert_eq!(marks_of_call(&s, &c.session_id, TOOL, &all), (true, false));
        s.move_session_to_project(&c.session_id, None).unwrap();
        assert!(read(&all, &c).await.is_err());
    }
}

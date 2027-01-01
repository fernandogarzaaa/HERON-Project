//! The tool an agent uses to join a call the owner asked it to join. It asks the owner first, every
//! time it would have to for anything else that reaches other people.

use super::{place_of, shown_name, Ask};
use crate::permissions::Effect;
use crate::tools::{arg_str, schema, FnTool, ToolCtx};
use anyhow::{Context, Result};
use serde_json::{json, Value};

fn text<'a>(args: &'a Value, name: &str) -> &'a str {
    args[name].as_str().unwrap_or_default().trim()
}

fn who(ctx: &ToolCtx) -> (String, String) {
    let id = crate::agents::session_agent(&ctx.store, &ctx.session_id);
    let name = if id == "heron" { ctx.cfg.agent.name.clone() } else { crate::agents::agent_label(&ctx.store, &id) };
    (id, name)
}

/// What the owner reads before allowing it: everything that will be shown or may be said there.
fn detail(args: &Value, ctx: &ToolCtx) -> String {
    let place = place_of(text(args, "link")).map_or("a video", |p| p.name());
    let about = text(args, "about");
    let about = if about.is_empty() { "Nothing else is passed on.".to_string() } else { format!("It may tell the people there: {about}") };
    format!("Join a {place} call as \"{}\".\n{}\nIt listens, writes down what is said, and answers when named. {about}", shown_name(&who(ctx).1), text(args, "link"))
}

async fn run(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let calls = super::for_home(&ctx.cfg.home).context("Joining a call needs the Heron app to be running.")?;
    let ask = Ask { link: arg_str(args, "link")?.into(), agent_id: who(ctx).0, brief: text(args, "about").into() };
    let call = calls.join(&ask).await?;
    Ok(format!("Asked to join the {} call as \"{}\". The host may have to let it in. The owner can follow it on the Calls screen, where the notes and suggested tasks will be afterwards.", call.place.name(), call.shown_name))
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: "join_call",
        description: "Join a video call on Google Meet, Microsoft Teams or Zoom. Only when the owner asked you to join it. You are shown as an AI that is listening; you answer when someone says your name, and the owner gets notes and suggested tasks afterwards.",
        parameters: schema(
            json!({
                "link": {"type": "string", "description": "The call's own https:// link, passcode included"},
                "about": {"type": "string", "description": "What to know or do in the call, from the owner. People in the call may be told this, so leave out anything private."}
            }),
            &["link"],
        ),
        summary: |a| format!("join the {} call at {}", place_of(text(a, "link")).map_or("video", |p| p.name()), text(a, "link").split('?').next().unwrap_or_default()),
        risk: |_, _| Effect::ExternalWrite,
        detail: Some(detail),
        untrusted: false,
        target: None,
        run: |a, c| Box::pin(run(a, c)),
    }]
}

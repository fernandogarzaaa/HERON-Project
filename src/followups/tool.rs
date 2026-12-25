//! Lets the owner ask about their follow-ups in a conversation. It reads; it changes nothing.

use super::{FollowUp, Side, State};
use crate::permissions::Effect;
use crate::tools::{schema, FnTool};
use serde_json::json;

fn line(f: &FollowUp) -> String {
    let asked = if f.maybe_me { " (perhaps the user themself: they have not said yet)" } else { "" };
    let who = if f.side == Side::Mine { "The user promised".to_string() } else { format!("{}{}{asked} owes", f.who, if f.address.is_empty() { String::new() } else { format!(" <{}>", f.address) }) };
    let due = f.due.as_deref().map(|d| format!(", due {d}")).unwrap_or_default();
    format!("- {who}: {} ({}, {}{due}). Words: \"{}\"", f.what, f.place, super::day_name(f.at), f.quote)
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: "list_follow_ups",
        description: "List what is still open between the user and other people: replies they wait for, what others promised, and what the user promised, from their calls and mail. It cannot send anything.",
        parameters: schema(json!({}), &[]),
        summary: |_| "open follow-ups".into(),
        risk: |_, _| Effect::LocalRead,
        detail: None,
        untrusted: true,
        target: None,
        run: |_, ctx| {
            Box::pin(async move {
                let open: Vec<String> = super::list(&ctx.store).iter().filter(|f| f.state == State::Open).take(60).map(line).collect();
                Ok(if open.is_empty() { "No open follow-ups.".into() } else { crate::util::wrap_untrusted("follow-ups", &open.join("\n")) })
            })
        },
    }]
}

//! Lets the owner ask about their bills in a conversation. It reads; it changes nothing.

use super::Every;
use crate::permissions::Effect;
use crate::tools::{schema, FnTool};
use serde_json::json;

fn line(b: &super::Bill, now: i64) -> String {
    let v = b.view(now);
    let every = v.every.map(|e| match e { Every::Week => " a week", Every::Month => " a month", Every::Quarter => " every three months", Every::Year => " a year" }).unwrap_or_default();
    let price = v.amount.map(|m| format!(", {}{every}", m.text())).unwrap_or_default();
    let next = v.next.map(|e| format!(", {} {}{}", super::run::happens(&e), if e.guessed { "about " } else { "on " }, super::day_text(&e.day))).unwrap_or_default();
    let new = if b.is_new() { ", not confirmed by the user" } else { "" };
    let ended = if b.ended.is_some() { ", cancelled" } else { "" };
    format!("- {} ({}{price}{next}{ended}{new})", b.name, if v.subscription { "subscription" } else { "bill" })
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: "list_bills",
        description: "List the user's subscriptions and bills found in their mail: what each costs, when it renews or is due, and what they come to in a month. It cannot pay or cancel anything.",
        parameters: schema(json!({}), &[]),
        summary: |_| "bills and subscriptions".into(),
        risk: |_, _| Effect::LocalRead,
        detail: None,
        untrusted: true,
        target: None,
        run: |_, ctx| {
            Box::pin(async move {
                let now = crate::util::now_ts();
                let bills: Vec<_> = super::list(&ctx.store).into_iter().filter(super::Bill::counts).collect();
                if bills.is_empty() {
                    return Ok("No bills found. Heron looks for them in the mail once the user turns that on under Bills.".into());
                }
                let mut lines: Vec<String> = bills.iter().map(|b| line(b, now)).collect();
                let total = super::a_month(&bills, now);
                if !total.is_empty() {
                    lines.push(format!("Subscriptions come to about {} a month.", total.iter().map(|m| m.text()).collect::<Vec<_>>().join(" and ")));
                }
                Ok(crate::util::wrap_untrusted("bills", &lines.join("\n")))
            })
        },
    }]
}

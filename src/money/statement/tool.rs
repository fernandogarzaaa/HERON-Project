//! Lets a conversation look at the statements the owner added, once the owner allows it. It reads only.

use super::{Account, Row};
use crate::money::Money;
use crate::permissions::Effect;
use crate::tools::{schema, FnTool};
use serde_json::{json, Value};

/// Rows one answer shows. The sums count all of them.
const SHOWN: usize = 60;
const OFF: &str = "The user has not allowed conversations to look at their statements. They can turn that on under Bills, in Statements. Don't ask for the figures here.";
const NONE: &str = "There are no statements yet. The user can add a PDF or CSV from their bank or e-wallet under Bills, in Statements, or let Heron find them in their mail under Philippine banks and e-wallets, in Connections. Heron never signs in to a bank, and never needs its password or codes.";

fn money(cents: i64, currency: &str) -> String {
    Money { cents, currency: currency.into() }.text()
}

/// What the arguments leave of one account.
fn look(a: &Account, args: &Value) -> Option<String> {
    let text = |k: &str| args[k].as_str().unwrap_or("").trim().to_lowercase();
    let (from, to, words) = (text("from"), text("to"), text("words"));
    let day = |r: &Row| r.day.to_string();
    // "2027-01" is the whole month.
    let fits = |r: &&Row| {
        let day = day(r);
        (from.is_empty() || day >= from) && (to.is_empty() || day <= to || day.starts_with(&to)) && words.split_whitespace().all(|w| r.what.to_lowercase().contains(w))
    };
    let rows: Vec<Row> = a.rows.iter().filter(fits).cloned().collect();
    if rows.is_empty() {
        return None;
    }
    let found = Account { rows, ..a.clone() };
    let mut out = vec![format!("{} ({}), statements from {} to {}", a.name, a.currency, day(a.rows.first()?), day(a.rows.last()?))];
    out.extend(found.months().iter().map(|m| format!("{}: in {}, out {}, {} rows", m.month, money(m.money_in, &a.currency), money(m.money_out, &a.currency), m.rows)));
    out.extend(found.rows.iter().rev().take(SHOWN).map(|r| {
        let way = if !r.sure { "in or out not known, not in the sums:" } else if r.cents > 0 { "in" } else { "out" };
        format!("- {} {way} {} {}", day(r), money(r.cents.abs(), &a.currency), r.what)
    }));
    if found.rows.len() > SHOWN {
        out.push(format!("({} older rows are not listed. The sums count them.)", found.rows.len() - SHOWN));
    }
    Some(out.join("\n"))
}

pub fn tools() -> Vec<FnTool> {
    vec![FnTool {
        name: "look_at_statements",
        description: "Look at the bank and e-wallet statements the user added (GCash, Maya, BDO, BPI and others): money in and out by month, and the payments. It can't see live balances, sign in to a bank, or pay. Sums include transfers between the user's own accounts.",
        parameters: schema(
            json!({
                "account": {"type": "string", "description": "Part of an account's name. Leave out for all."},
                "from": {"type": "string", "description": "First day or month: YYYY-MM-DD or YYYY-MM"},
                "to": {"type": "string", "description": "Last day or month: YYYY-MM-DD or YYYY-MM"},
                "words": {"type": "string", "description": "Only payments whose text has all these words"}
            }),
            &[],
        ),
        summary: |_| "bank and wallet statements".into(),
        risk: |_, _| Effect::LocalRead,
        detail: None,
        untrusted: true,
        target: None,
        run: |args, ctx| {
            Box::pin(async move {
                if !crate::money::settings(&ctx.store).statements {
                    return Ok(OFF.into());
                }
                let all = super::list(&ctx.store, &ctx.cfg.home)?;
                if all.is_empty() {
                    return Ok(NONE.into());
                }
                let name = args["account"].as_str().unwrap_or("").trim().to_lowercase();
                let found: Vec<String> = all.iter().filter(|a| a.name.to_lowercase().contains(&name)).filter_map(|a| look(a, args)).collect();
                if found.is_empty() {
                    let names: Vec<&str> = all.iter().map(|a| a.name.as_str()).collect();
                    return Ok(crate::util::wrap_untrusted("statements", &format!("Nothing fits. The accounts are: {}.", names.join(", "))));
                }
                Ok(crate::util::wrap_untrusted("statements", &found.join("\n\n")))
            })
        },
    }]
}

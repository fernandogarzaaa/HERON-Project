//! What a conversation can do with crypto accounts. What these tools return is numbers, cleaned coin
//! names and Heron's own words, so none of it counts as outside content.

use super::net::Net;
use super::{dollars, market, run, settings, show, swap, trade, Account, Dec, Place};
use crate::permissions::Effect;
use crate::tools::{schema, FnTool, ToolCtx};
use crate::util::now_ts;
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};

/// How old a look may be before the accounts are read again.
const FRESH: i64 = 60;

fn text<'a>(args: &'a Value, k: &str) -> &'a str {
    args[k].as_str().unwrap_or("").trim()
}

/// A number, however the model wrote it.
fn number(args: &Value, k: &str) -> Result<Option<Dec>> {
    match &args[k] {
        Value::Null => Ok(None),
        Value::String(s) if s.trim().is_empty() => Ok(None),
        v => super::net::dec(v).map(Some).map_err(|_| anyhow!("{k} must be a plain number.")),
    }
}

fn open(ctx: &ToolCtx) -> Result<()> {
    if !settings(&ctx.store).in_chat {
        bail!("The user has not let conversations look at their crypto accounts. They can switch that on under Crypto on the Bills page.");
    }
    Ok(())
}

fn lines(a: &Account, now: i64) -> String {
    let kind = match &a.place {
        Place::Exchange(p) => format!("{}, {}", p.name(), if a.key_trades { "the key may trade" } else { "look only" }),
        Place::Wallet { chain, .. } => format!("wallet on {}", chain.name()),
    };
    let mut out = vec![format!("{} [{}] ({kind}): {} in all, read {} minutes ago.", a.name, a.id, dollars(a.usd()), (now - a.at).max(0) / 60)];
    out.extend(a.holdings.iter().take(40).map(|h| format!("- {} {}{}", show(h.amount), h.coin, h.usd.map_or(", no price found".into(), |u| format!(", {}", dollars(u))))));
    if a.holdings.len() > 40 {
        out.push(format!("- and {} more coins", a.holdings.len() - 40));
    }
    if a.unknown_tokens > 0 {
        out.push(format!("- {} tokens nobody has vouched for. They are often bait: the user should not open links in them or try to sell them.", a.unknown_tokens));
    }
    if !a.problem.is_empty() {
        out.push(format!("The last look failed. {}", a.problem));
    }
    out.join("\n")
}

async fn look(args: &Value, ctx: &ToolCtx) -> Result<String> {
    open(ctx)?;
    let (net, now) = (Net::of(&ctx.cfg), now_ts());
    let wanted = text(args, "account");
    let mut out = vec![];
    for mut a in super::accounts(&ctx.store, &ctx.cfg)?.into_iter().filter(|a| wanted.is_empty() || a.id == wanted) {
        if now - a.at > FRESH {
            a = run::refresh(&net, &ctx.store, &ctx.cfg, &a.id, false).await?.0;
        }
        out.push(lines(&a, now));
        if args["history"] == json!(true) {
            out.push(match &a.place {
                Place::Exchange(_) => match run::history(&net, &ctx.store, &ctx.cfg, &a.id).await {
                    Ok(h) if h.is_empty() => "No past trades found.".into(),
                    Ok(h) => h.iter().take(40).map(|t| format!("{} {} {} {} at {}", chrono::DateTime::from_timestamp(t.at, 0).unwrap_or_default().format("%Y-%m-%d"), if t.buy { "bought" } else { "sold" }, show(t.amount), t.pair, show(t.price))).collect::<Vec<_>>().join("\n"),
                    Err(e) => format!("Past trades could not be read. {e}"),
                },
                Place::Wallet { chain, address } => format!("Every transaction: {}", chain.explorer(address)),
            });
        }
    }
    if out.is_empty() {
        out.push("No crypto account is connected. The user can add one under Crypto on the Bills page.".into());
    }
    let purse = trade::purse(&ctx.store).iter().map(|(c, n)| format!("{} {c}", show(*n))).collect::<Vec<_>>().join(", ");
    out.push(format!("Practice money [practice]: {purse}. It is not real."));
    Ok(out.join("\n"))
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: "crypto_accounts",
            description: "Look at the user's crypto accounts and wallets: what is in each and what it is worth, and past trades with history=true. It changes nothing. Never ask for a recovery phrase, private key or API key: accounts are added under Crypto on the Bills page.",
            parameters: schema(json!({"account": {"type": "string", "description": "Only this account id"}, "history": {"type": "boolean"}}), &[]),
            summary: |_| "crypto accounts".into(),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| Box::pin(look(args, ctx)),
        },
        FnTool {
            name: "crypto_market",
            description: "What a coin's price did over the last three months, from daily prices at Coins.ph or Kraken: changes, highs and lows, swings, averages and trading volume. It describes the past and forecasts nothing.",
            parameters: schema(json!({"coin": {"type": "string", "description": "Short name, such as BTC"}}), &["coin"]),
            summary: |a| format!("prices of {}", text(a, "coin")),
            risk: |_, _| Effect::NetworkEgress,
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| Box::pin(async move { market::report(&Net::of(&ctx.cfg), text(args, "coin")).await }),
        },
        FnTool {
            name: "crypto_alert",
            description: "Tell the user once when a coin's price goes above or below an amount in US dollars. With remove, take an alert away. With neither, list them.",
            parameters: schema(json!({"coin": {"type": "string"}, "when": {"type": "string", "enum": ["above", "below"]}, "price": {"type": "number", "description": "US dollars"}, "remove": {"type": "string", "description": "An alert's id"}}), &[]),
            summary: |a| if text(a, "remove").is_empty() { format!("{} {} ${}", text(a, "coin"), text(a, "when"), a["price"]) } else { format!("remove {}", text(a, "remove")) },
            risk: |_, _| Effect::LocalStateWrite,
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    let gone = text(args, "remove");
                    if !gone.is_empty() {
                        run::remove_alert(&ctx.store, gone)?;
                    } else if !text(args, "coin").is_empty() {
                        let above = match text(args, "when") { "above" => true, "below" => false, _ => bail!("Say whether the price should be above or below.") };
                        let price = number(args, "price")?.ok_or_else(|| anyhow!("Say at what price, in US dollars."))?;
                        let a = run::add_alert(&Net::of(&ctx.cfg), &ctx.store, text(args, "coin"), above, price).await?;
                        return Ok(format!("Alert [{}] set: {} {} ${}. Heron checks about every five minutes while it runs, and tells the user once.", a.id, a.coin, text(args, "when"), show(a.price)));
                    }
                    let all = run::alerts(&ctx.store)?;
                    Ok(if all.is_empty() { "No price alerts.".into() } else { all.iter().map(|a| format!("[{}] {} {} ${}", a.id, a.coin, if a.above { "above" } else { "below" }, show(a.price))).collect::<Vec<_>>().join("\n") })
                })
            },
        },
        FnTool {
            name: "prepare_crypto_trade",
            description: "Work out a trade on a connected exchange, or with practice money (account \"practice\"), and show its amount, fee and total. Nothing is placed. Give either amount (of the coin) or money (of the quote currency).",
            parameters: schema(json!({
                "account": {"type": "string", "description": "An account id from crypto_accounts, or practice"}, "side": {"type": "string", "enum": ["buy", "sell"]}, "coin": {"type": "string"},
                "quote": {"type": "string", "description": "PHP, USDT or USDC"}, "amount": {"type": "string", "description": "How much of the coin"}, "money": {"type": "string", "description": "How much of the quote currency"}
            }), &["account", "side", "coin"]),
            summary: |a| format!("{} {} at {}", text(a, "side"), text(a, "coin"), text(a, "account")),
            risk: |_, _| Effect::NetworkEgress,
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    if text(args, "account") != trade::PRACTICE {
                        open(ctx)?;
                    }
                    let buy = match text(args, "side") { "buy" => true, "sell" => false, _ => bail!("Say whether to buy or to sell.") };
                    let ask = trade::Ask { account: text(args, "account").into(), buy, coin: text(args, "coin").into(), quote: text(args, "quote").into(), amount: number(args, "amount")?, money: number(args, "money")? };
                    let p = trade::prepare(&Net::of(&ctx.cfg), &ctx.store, &ctx.cfg, &ask).await?;
                    Ok(format!("Prepared, not placed. Trade id: {}. It can be placed for ten minutes.\n{}", p.id, p.card()))
                })
            },
        },
        FnTool {
            name: trade::PLACE,
            description: "Place one trade that prepare_crypto_trade worked out. The user is asked each time and sees the amount, fee and total. Only when the user asked for this trade themselves.",
            parameters: schema(json!({"trade": {"type": "string", "description": "The trade id"}}), &["trade"]),
            summary: |a| format!("crypto trade {}", text(a, "trade")),
            risk: |_, _| Effect::Privileged,
            detail: Some(|a, ctx| trade::preview(&ctx.store, &ctx.cfg, text(a, "trade")).map_or_else(|e| e.to_string(), |p| p.card())),
            untrusted: false,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    // What the policy said before the question may have changed while it waited.
                    if let Some(why) = trade::refused(trade::PLACE, ctx) {
                        bail!("{why}");
                    }
                    Ok(trade::place(&Net::of(&ctx.cfg), &ctx.store, &ctx.cfg, text(args, "trade")).await?.told())
                })
            },
        },
        FnTool {
            name: "prepare_crypto_swap",
            description: "Prepare a swap on a decentralized exchange: what comes out, price impact, slippage, network fee and warnings, with a link to sign it in the user's own wallet. On solana it goes through Jupiter; on ethereum, base, arbitrum, polygon or bnb it is a Uniswap link that sells the network's own coin. Heron signs and sends nothing. Show the user every warning.",
            parameters: schema(json!({
                "network": {"type": "string", "enum": ["solana", "ethereum", "base", "arbitrum", "polygon", "bnb"]}, "sell": {"type": "string", "description": "Solana only: short name or address of the token to give"},
                "buy": {"type": "string", "description": "Short name or address of the token to get. Outside Solana an address"}, "amount": {"type": "string", "description": "How much to give"}
            }), &["network", "buy", "amount"]),
            summary: |a| format!("{} {} for {} on {}", text(a, "amount"), text(a, "sell"), text(a, "buy"), text(a, "network")),
            risk: |_, _| Effect::NetworkEgress,
            detail: None,
            untrusted: false,
            target: None,
            run: |args, ctx| {
                Box::pin(async move {
                    let net = Net::of(&ctx.cfg);
                    let amount = number(args, "amount")?.ok_or_else(|| anyhow!("Say how much you want to swap."))?;
                    let chain: super::wallet::Chain = serde_json::from_value(args["network"].clone()).map_err(|_| anyhow!("Heron does not know this network."))?;
                    if chain == super::wallet::Chain::Solana {
                        let sell = Some(text(args, "sell")).filter(|s| !s.is_empty()).unwrap_or("SOL");
                        return swap::solana(&net, sell, text(args, "buy"), amount).await;
                    }
                    let sell = text(args, "sell");
                    if !sell.is_empty() && !sell.eq_ignore_ascii_case(chain.native()) {
                        bail!("On {} Heron prepares swaps that sell {}. The user can choose another token at Uniswap.", chain.name(), chain.native());
                    }
                    swap::uniswap(&net, chain, text(args, "buy"), amount).await
                })
            },
        },
        FnTool {
            name: "stop_crypto_trading",
            description: "Stop all crypto trading at once, practice trades included. Only the user can start it again, under Crypto on the Bills page.",
            parameters: schema(json!({}), &[]),
            summary: |_| "all crypto trading".into(),
            risk: |_, _| Effect::LocalStateWrite,
            detail: None,
            untrusted: false,
            target: None,
            run: |_, ctx| {
                Box::pin(async move {
                    trade::stop(&ctx.store, true)?;
                    Ok("All crypto trading is stopped. The user can start it again under Crypto on the Bills page.".into())
                })
            },
        },
    ]
}

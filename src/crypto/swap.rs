//! Swaps on decentralized exchanges. Heron prepares them: what comes out, what it costs and what to be
//! wary of. The owner signs in their own wallet. Heron holds no key and sends nothing.

use super::net::{dec, whole, Net, Req};
use super::wallet::{read_address, Chain, SOL};
use super::{coin, dollars, show, Dec};
use anyhow::{anyhow, bail, Result};
use serde_json::{json, Value};

struct Token {
    id: String,
    name: String,
    decimals: u32,
    usd: Option<Dec>,
    wary: Vec<String>,
}

fn is_mint(text: &str) -> bool {
    read_address(text, Some(Chain::Solana)).is_ok()
}

/// A Solana token by its address, or by its short name when exactly one vouched-for token has it.
async fn token(net: &Net, text: &str) -> Result<Token> {
    let text = text.trim();
    let mint = if is_mint(text) { Some(text.to_string()) } else if text.eq_ignore_ascii_case("SOL") { Some(SOL.into()) } else { None };
    let named = coin(text);
    let Some(query) = mint.clone().or_else(|| named.clone()) else { bail!("Name the token by its short name or its address.") };
    let v = net.ask("Jupiter", Req::get(format!("https://api.jup.ag/tokens/v2/search?query={query}"))).await?;
    let all = v.as_array().cloned().unwrap_or_default();
    let short = |t: &Value| t["symbol"].as_str().and_then(coin);
    let sure = |t: &&Value| t["isVerified"] == json!(true);
    let found = match &mint {
        Some(m) => all.iter().find(|t| t["id"] == m.as_str()).ok_or_else(|| anyhow!("Jupiter does not know this token."))?,
        None => {
            let same: Vec<&Value> = all.iter().filter(|t| short(t) == named).collect();
            let vouched: Vec<&&Value> = same.iter().filter(|t| sure(t)).collect();
            match vouched.as_slice() {
                [one] => **one,
                [] => bail!("No vouched-for token is called {query}. {} Get its address from the project's own website.", if same.is_empty() { String::new() } else { format!("{} others use that name, which is a common trick.", same.len()) }),
                _ => bail!("{} vouched-for tokens are called {query}. Give the address of the one you mean.", vouched.len()),
            }
        }
    };
    let id = found["id"].as_str().filter(|id| is_mint(id)).ok_or_else(|| anyhow!("Jupiter's answer could not be read."))?.to_string();
    let decimals = found["decimals"].as_u64().filter(|d| *d <= 18).ok_or_else(|| anyhow!("Jupiter's answer could not be read."))? as u32;
    let name = short(found).unwrap_or_else(|| "a token without a plain name".into());
    let mut wary = vec![];
    let mut say = |s: String| wary.push(format!("{name}: {s}"));
    if !sure(&found) {
        say("nobody has vouched for this token. Many such tokens are made to take your money.".into());
        // The same name on a vouched-for token is the look-alike trick.
        let other = net.ask("Jupiter", Req::get(format!("https://api.jup.ag/tokens/v2/search?query={name}"))).await.ok();
        if other.iter().flat_map(|v| v.as_array().into_iter().flatten()).any(|t| sure(&t) && short(t).as_deref() == Some(&name) && t["id"] != found["id"]) {
            say("it has the same name as a well-known token and is not that one.".into());
        }
        if found["mintAuthority"].is_string() {
            say("its maker can still make more of it at any time.".into());
        }
        if found["freezeAuthority"].is_string() {
            say("its maker can freeze it in your wallet, so that you can't sell.".into());
        }
    }
    if found["audit"]["isSus"] == json!(true) {
        say("Jupiter marks it as suspicious.".into());
    }
    if let Ok(l) = dec(&found["liquidity"]) {
        if l < Dec::from(50_000) {
            say(format!("only {} is there to trade against, so you may not be able to sell it again.", dollars(l)));
        }
    }
    if let Ok(top) = dec(&found["audit"]["topHoldersPercentage"]) {
        if top > Dec::from(40) && !sure(&found) {
            say(format!("its largest holders have {}% of it.", show(top.round_dp(0))));
        }
    }
    let made = found["firstPool"]["createdAt"].as_str().and_then(|t| chrono::DateTime::parse_from_rfc3339(t).ok()).map(|t| t.timestamp());
    if made.is_some_and(|t| crate::util::now_ts() - t < 7 * 86_400) {
        say("it is less than a week old.".into());
    }
    Ok(Token { usd: dec(&found["usdPrice"]).ok(), id, name, decimals, wary })
}

/// A swap on Solana through Jupiter, which looks for the best way over Raydium, Orca, Meteora and others.
pub async fn solana(net: &Net, sell: &str, buy: &str, amount: Dec) -> Result<String> {
    if amount <= Dec::ZERO {
        bail!("Say how much you want to swap.");
    }
    let (from, to) = (token(net, sell).await?, token(net, buy).await?);
    if from.id == to.id {
        bail!("These are the same token.");
    }
    let units = Dec::from(10u64.pow(from.decimals)).checked_mul(amount).map(|u| u.floor()).filter(|u| *u > Dec::ZERO).ok_or_else(|| anyhow!("That amount can't be swapped."))?;
    // No wallet is named, so the answer is a price and holds nothing to sign.
    let v = net.ask("Jupiter", Req::get(format!("https://api.jup.ag/swap/v2/order?inputMint={}&outputMint={}&amount={}", from.id, to.id, units.normalize()))).await?;
    let coins = |k: &str| dec(&v[k]).ok().and_then(|u| u.checked_div(Dec::from(10u64.pow(to.decimals))));
    let (Some(out), Some(least)) = (coins("outAmount").filter(|n| *n > Dec::ZERO), coins("otherAmountThreshold")) else { bail!("Jupiter found no way to swap this.") };
    let mut lines = vec![
        "Swap on Solana, through Jupiter. Nothing was sent: you sign it in your own wallet.".to_string(),
        format!("You give: {} {}{}", show(amount), from.name, from.usd.and_then(|p| p.checked_mul(amount)).map(|u| format!(" (about {})", dollars(u))).unwrap_or_default()),
        format!("You get: about {} {}{}", show(out), to.name, to.usd.and_then(|p| p.checked_mul(out)).map(|u| format!(" (about {})", dollars(u))).unwrap_or_default()),
        format!("At least: {} {}, with slippage of up to {}%", show(least), to.name, show(Dec::new(whole(&v["slippageBps"]), 2))),
    ];
    let mut wary: Vec<String> = from.wary.into_iter().chain(to.wary).collect();
    match dec(&v["priceImpact"]).map(|p| p.abs()) {
        Ok(p) => {
            lines.push(format!("Price impact: {}%", show(p.round_dp(2))));
            if p >= Dec::from(5) {
                wary.push(format!("This swap moves the price by {}% against you. Don't do it at this size.", show(p.round_dp(1))));
            } else if p >= Dec::ONE {
                wary.push("This swap moves the price noticeably. A smaller amount costs less.".into());
            }
        }
        Err(_) => wary.push("Jupiter did not say how much this swap moves the price. Check it before you sign.".into()),
    }
    let network = whole(&v["signatureFeeLamports"]) + whole(&v["prioritizationFeeLamports"]);
    lines.push(if network > 0 { format!("Network fee: about {} SOL", show(Dec::new(network, 9))) } else { "Network fee: your wallet shows it before you sign, usually well under 0.01 SOL".into() });
    if whole(&v["rentFeeLamports"]) > 0 {
        lines.push(format!("Once, for a place to keep the new token: {} SOL", show(Dec::new(whole(&v["rentFeeLamports"]), 9))));
    }
    lines.push(format!("Jupiter's fee: {}%, already taken off", show(Dec::new(whole(&v["feeBps"]), 2))));
    lines.extend(wary.iter().map(|w| format!("Warning: {w}")));
    lines.push(format!("Addresses: {} is {}, {} is {}. Compare them in your wallet before you sign.", from.name, from.id, to.name, to.id));
    let caip = |id: &str| format!("solana:101/{}", if id == SOL { "nativeToken:501".into() } else { format!("address:{id}") });
    let enc = |s: String| url::form_urlencoded::byte_serialize(s.as_bytes()).collect::<String>();
    lines.push(format!("Open in Phantom on a phone: https://phantom.com/ul/v1/swap?buy={}&sell={}", enc(caip(&to.id)), enc(caip(&from.id))));
    lines.push(format!("Open at Jupiter with any Solana wallet: https://jup.ag/swap?sell={}&buy={}", from.id, to.id));
    lines.push("The price changes until you sign. Sign only what your wallet shows with these same tokens and amounts.".into());
    Ok(lines.join("\n"))
}

/// A swap on Uniswap. Heron has no quote there, so it says what it knows about the token and where to go.
pub async fn uniswap(net: &Net, chain: Chain, buy: &str, amount: Dec) -> Result<String> {
    let (theirs, app) = match chain {
        Chain::Ethereum => ("ethereum", "mainnet"),
        Chain::Base => ("base", "base"),
        Chain::Arbitrum => ("arbitrum", "arbitrum"),
        Chain::Polygon => ("polygon", "polygon"),
        Chain::Bnb => ("bsc", "bnb"),
        Chain::Solana | Chain::Bitcoin => bail!("Uniswap is not on {}.", chain.name()),
    };
    if amount <= Dec::ZERO {
        bail!("Say how much you want to swap.");
    }
    let (_, address) = read_address(buy, Some(chain)).map_err(|_| anyhow!("On {} Heron needs the token's address, because anyone can use any name there. Get it from the project's own website.", chain.name()))?;
    let v = net.ask("DexScreener", Req::get(format!("https://api.dexscreener.com/tokens/v1/{theirs}/{address}"))).await?;
    let mine = |p: &&Value| p["baseToken"]["address"].as_str().is_some_and(|a| a.eq_ignore_ascii_case(&address));
    let pairs: Vec<&Value> = v.as_array().into_iter().flatten().filter(mine).collect();
    let deep = |p: &Value| dec(&p["liquidity"]["usd"]).unwrap_or_default();
    let top = pairs.iter().max_by_key(|p| deep(p)).ok_or_else(|| anyhow!("Nobody trades this token on {}. Check the address and the network.", chain.name()))?;
    let name = top["baseToken"]["symbol"].as_str().and_then(coin).unwrap_or_else(|| "a token without a plain name".into());
    let all: Dec = pairs.iter().map(|p| deep(p)).sum();
    let mut lines = vec![
        format!("Swap {} {} for {name} on {}. Nothing was sent: you sign it in your own wallet.", show(amount), chain.native(), chain.name()),
        format!("{name} is at ${} now. {} is there to trade against.", dec(&top["priceUsd"]).map(show).unwrap_or_else(|_| "an unknown price".into()), dollars(all)),
        "Heron has no quote here. Uniswap shows the price impact, the slippage and the network fee before you sign. Stop if the price impact is above 5%.".into(),
        "Warning: Heron can't tell whether anyone vouches for this token. Compare its address with the project's own website.".into(),
    ];
    if all < Dec::from(50_000) {
        lines.push("Warning: very little is there to trade against, so you may not be able to sell it again.".into());
    }
    if pairs.iter().filter_map(|p| p["pairCreatedAt"].as_i64()).min().is_some_and(|t| crate::util::now_ts() - t / 1000 < 7 * 86_400) {
        lines.push("Warning: it has been traded for less than a week.".into());
    }
    lines.push("Warning: if your wallet asks for permission to spend a token, allow only the amount of this swap, never an unlimited one. An unlimited one lets that contract take all of it later.".into());
    lines.push(format!("Address: {address}"));
    lines.push(format!("Open at Uniswap: https://app.uniswap.org/swap?chain={app}&outputCurrency={address}&value={}&field=input", amount.normalize()));
    Ok(lines.join("\n"))
}

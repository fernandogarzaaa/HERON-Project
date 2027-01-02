//! Wallets, by their public address alone. Anyone may look at an address; nobody can spend from it.

use super::net::{dec, Net, Req};
use super::{coin, exchange, Dec, Holding, Platform};
use anyhow::{anyhow, bail, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256};
use std::collections::HashMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Chain {
    Solana,
    Bitcoin,
    Ethereum,
    Base,
    Arbitrum,
    Polygon,
    Bnb,
}

/// A dollar coin on an Ethereum-like chain: its name, its contract and its decimals.
type Known = (&'static str, &'static str, u32);

impl Chain {
    pub const ALL: [Chain; 7] = [Chain::Solana, Chain::Bitcoin, Chain::Ethereum, Chain::Base, Chain::Arbitrum, Chain::Polygon, Chain::Bnb];

    pub fn name(self) -> &'static str {
        match self {
            Chain::Solana => "Solana",
            Chain::Bitcoin => "Bitcoin",
            Chain::Ethereum => "Ethereum",
            Chain::Base => "Base",
            Chain::Arbitrum => "Arbitrum",
            Chain::Polygon => "Polygon",
            Chain::Bnb => "BNB Smart Chain",
        }
    }

    pub fn native(self) -> &'static str {
        match self {
            Chain::Solana => "SOL",
            Chain::Bitcoin => "BTC",
            Chain::Ethereum | Chain::Base | Chain::Arbitrum => "ETH",
            Chain::Polygon => "POL",
            Chain::Bnb => "BNB",
        }
    }

    /// Where the owner can read every transaction of an address.
    pub fn explorer(self, address: &str) -> String {
        match self {
            Chain::Solana => format!("https://solscan.io/account/{address}"),
            Chain::Bitcoin => format!("https://mempool.space/address/{address}"),
            Chain::Ethereum => format!("https://etherscan.io/address/{address}"),
            Chain::Base => format!("https://basescan.org/address/{address}"),
            Chain::Arbitrum => format!("https://arbiscan.io/address/{address}"),
            Chain::Polygon => format!("https://polygonscan.com/address/{address}"),
            Chain::Bnb => format!("https://bscscan.com/address/{address}"),
        }
    }

    /// The chain's own or a public door, and the dollar coins Heron knows there. Their contracts are the
    /// issuer's, see docs/designs/crypto.md.
    fn evm(self) -> Option<(&'static str, &'static [Known])> {
        Some(match self {
            Chain::Ethereum => ("https://ethereum-rpc.publicnode.com", &[("USDC", "0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", 6), ("USDT", "0xdAC17F958D2ee523a2206206994597C13D831ec7", 6)]),
            Chain::Base => ("https://mainnet.base.org", &[("USDC", "0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913", 6)]),
            Chain::Arbitrum => ("https://arb1.arbitrum.io/rpc", &[("USDC", "0xaf88d065e77c8cC2239327C5EDb3A432268e5831", 6), ("USDT", "0xFd086bC7CD5C481DCC9C85ebE478A1C0b69FCbb9", 6)]),
            Chain::Polygon => ("https://polygon-bor-rpc.publicnode.com", &[("USDC", "0x3c499c542cEF5E3811e1192ce70d8cC03d5c3359", 6)]),
            Chain::Bnb => ("https://bsc-dataseed.bnbchain.org", &[("USDT", "0x55d398326f99059fF775485246999027B3197955", 18)]),
            Chain::Solana | Chain::Bitcoin => return None,
        })
    }
}

const B58: &[u8] = b"123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz";

fn base58(text: &str) -> Option<Vec<u8>> {
    if text.is_empty() || text.len() > 128 {
        return None;
    }
    let mut out: Vec<u8> = vec![];
    for c in text.bytes() {
        let mut carry = B58.iter().position(|b| *b == c)?;
        for byte in out.iter_mut() {
            carry += usize::from(*byte) * 58;
            *byte = (carry & 255) as u8;
            carry >>= 8;
        }
        while carry > 0 {
            out.push((carry & 255) as u8);
            carry >>= 8;
        }
    }
    out.extend(text.bytes().take_while(|c| *c == b'1').map(|_| 0));
    out.reverse();
    Some(out)
}

/// The bytes of a base58 text whose last four check the rest.
fn checked58(text: &str) -> Option<Vec<u8>> {
    let all = base58(text)?;
    let (body, sum) = all.split_at_checked(all.len().checked_sub(4)?)?;
    (Sha256::digest(Sha256::digest(body))[..4] == *sum).then(|| body.to_vec())
}

/// A Bitcoin address of the newer kind, with its checksum (BIP 173 and 350).
fn bech32(text: &str) -> bool {
    let low = text.to_ascii_lowercase();
    if text != low && text != text.to_ascii_uppercase() {
        return false;
    }
    let Some(data) = low.strip_prefix("bc1") else { return false };
    let Some(data) = data.bytes().map(|c| b"qpzry9x8gf2tvdw0s3jn54khce6mua7l".iter().position(|b| *b == c).map(|i| i as u32)).collect::<Option<Vec<u32>>>() else { return false };
    if !(39..=59).contains(&data.len()) {
        return false;
    }
    let mut sum: u32 = 1;
    // "bc" spread out as the standard says, then the data.
    for v in [3, 3, 0, 2, 3].into_iter().chain(data.iter().copied()) {
        let top = sum >> 25;
        sum = (sum & 0x1ff_ffff) << 5 ^ v;
        for (i, g) in [0x3b6a_57b2, 0x2650_8e6d, 0x1ea1_19fa, 0x3d42_33dd, 0x2a14_62b3].into_iter().enumerate() {
            if top >> i & 1 == 1 {
                sum ^= g;
            }
        }
    }
    sum == if data[0] == 0 { 1 } else { 0x2bc8_30a3 }
}

/// Twelve words or more: a recovery phrase, or nothing that belongs in these fields.
pub fn looks_phrase(text: &str) -> bool {
    text.split_whitespace().filter(|w| w.chars().all(char::is_alphabetic)).count() >= 12
}

/// Anything that could open a wallet.
pub fn looks_secret(text: &str) -> bool {
    let t = text.trim();
    let hex = t.strip_prefix("0x").unwrap_or(t);
    looks_phrase(t)
        || (hex.len() == 64 && hex.bytes().all(|b| b.is_ascii_hexdigit()))
        || (t.len() >= 80 && base58(t).is_some_and(|b| b.len() == 64))
        || (matches!(t.len(), 51 | 52) && t.starts_with(['5', 'K', 'L']) && checked58(t).is_some())
        || ["xprv", "yprv", "zprv", "tprv", "suiprivkey"].iter().any(|p| t.starts_with(p))
        // A Solana key as some tools write it: a list of 64 numbers.
        || (t.starts_with('[') && t.matches(',').count() == 63)
}

/// The chain and the address in what the owner typed, or why it is neither.
pub fn read_address(text: &str, chain: Option<Chain>) -> Result<(Chain, String)> {
    let t = text.trim();
    if looks_secret(t) {
        bail!("That looks like a private key or recovery phrase. Heron never takes those, and nothing was saved. Paste the public address. If you have typed the key anywhere else, move your coins to a new wallet.");
    }
    if ["xpub", "ypub", "zpub"].iter().any(|p| t.starts_with(p)) {
        bail!("That key shows every address you have. Paste one address instead.");
    }
    let found = if t.strip_prefix("0x").is_some_and(|h| h.len() == 40 && h.bytes().all(|b| b.is_ascii_hexdigit())) {
        chain.filter(|c| c.evm().is_some()).unwrap_or(Chain::Ethereum)
    } else if bech32(t) || (t.starts_with(['1', '3']) && checked58(t).is_some_and(|b| b.len() == 21 && matches!(b[0], 0 | 5))) {
        Chain::Bitcoin
    } else if base58(t).is_some_and(|b| b.len() == 32) {
        Chain::Solana
    } else {
        bail!("This is not a wallet address Heron knows. Copy it again from your wallet.");
    };
    if chain.is_some_and(|c| c != found) {
        bail!("This is an address on {}. Choose that network.", found.name());
    }
    Ok((found, t.to_string()))
}

fn scaled(units: u128, decimals: u32) -> Option<Dec> {
    Dec::try_from_i128_with_scale(i128::try_from(units).ok()?, decimals).ok()
}

fn hex_number(v: &Value) -> Option<u128> {
    let digits = v.as_str()?.strip_prefix("0x")?.trim_start_matches('0');
    if digits.is_empty() { Some(0) } else { u128::from_str_radix(digits, 16).ok() }
}

/// What is at an address, and how many tokens nobody has vouched for.
pub async fn holdings(net: &Net, chain: Chain, address: &str) -> Result<(Vec<Holding>, usize)> {
    let unread = || anyhow!("{}: the answer could not be read.", chain.name());
    match chain {
        Chain::Solana => return solana(net, address).await,
        Chain::Bitcoin => {
            let v = net.ask("mempool.space", Req::get(format!("https://mempool.space/api/address/{address}"))).await?;
            let n = |side: &str, k: &str| v[side][k].as_i64();
            let sum = |side: &str| Some(n(side, "funded_txo_sum")? - n(side, "spent_txo_sum")?);
            let sats = sum("chain_stats").ok_or_else(unread)? + sum("mempool_stats").unwrap_or(0);
            return Ok((priced(net, vec![("BTC", Dec::new(sats.max(0), 8))]).await, 0));
        }
        _ => {}
    }
    let (door, known) = chain.evm().ok_or_else(unread)?;
    let call = |method: &str, params: Value| Req { method: "POST", url: door.into(), headers: vec![], body: Some(("application/json", json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).to_string())) };
    let v = net.ask(chain.name(), call("eth_getBalance", json!([address, "latest"]))).await?;
    let mut held = vec![(chain.native(), hex_number(&v["result"]).and_then(|n| scaled(n, 18)).ok_or_else(unread)?)];
    for (name, contract, decimals) in known {
        let data = format!("0x70a08231{:0>64}", address[2..].to_ascii_lowercase());
        let v = net.ask(chain.name(), call("eth_call", json!([{"to": contract, "data": data}, "latest"]))).await?;
        held.push((name, hex_number(&v["result"]).and_then(|n| scaled(n, *decimals)).ok_or_else(unread)?));
    }
    Ok((priced(net, held).await, 0))
}

/// With what each is worth, by the prices at Coins.ph. Amounts stay without a worth when it has none.
async fn priced(net: &Net, held: Vec<(&str, Dec)>) -> Vec<Holding> {
    let held: Vec<_> = held.into_iter().filter(|(_, n)| *n > Dec::ZERO).collect();
    let prices = if held.is_empty() { HashMap::new() } else { exchange::prices(net, Platform::Coins).await.unwrap_or_default() };
    held.into_iter().map(|(name, amount)| Holding { coin: name.into(), amount, usd: exchange::worth(name, &prices).and_then(|p| p.checked_mul(amount)) }).collect()
}

pub(super) const SOL: &str = "So11111111111111111111111111111111111111112";

async fn solana(net: &Net, address: &str) -> Result<(Vec<Holding>, usize)> {
    let unread = || anyhow!("Solana: the answer could not be read.");
    let call = |method: &str, params: Value| Req { method: "POST", url: "https://api.mainnet-beta.solana.com/".into(), headers: vec![], body: Some(("application/json", json!({"jsonrpc": "2.0", "id": 1, "method": method, "params": params}).to_string())) };
    let v = net.ask("Solana", call("getBalance", json!([address]))).await?;
    let mut mints: Vec<(String, Dec)> = vec![(SOL.into(), Dec::new(v["result"]["value"].as_i64().ok_or_else(unread)?, 9))];
    for program in ["TokenkegQfeZyiNwAJbNbGKPFXCWuBvf9Ss623VQ5DA", "TokenzQdBNbLqP5VEhdkAS6EPFLC1PHnBqCXEpPxuEb"] {
        let v = net.ask("Solana", call("getTokenAccountsByOwner", json!([address, {"programId": program}, {"encoding": "jsonParsed"}]))).await?;
        for row in v["result"]["value"].as_array().ok_or_else(unread)? {
            let info = &row["account"]["data"]["parsed"]["info"];
            let (Some(mint), Ok(amount)) = (info["mint"].as_str(), dec(&info["tokenAmount"]["uiAmountString"])) else { continue };
            match mints.iter_mut().find(|(m, _)| m == mint) {
                _ if amount <= Dec::ZERO => {}
                // Wrapped SOL is a token account of its own: the same coin.
                Some((_, n)) => *n += amount,
                None => mints.push((mint.into(), amount)),
            }
        }
    }
    mints.retain(|(_, n)| *n > Dec::ZERO);
    let (mut out, mut unknown) = (vec![], mints.len());
    // Three rounds of a hundred: more than that in one wallet is mostly bait.
    for some in mints.chunks(100).take(3) {
        let list: Vec<&str> = some.iter().map(|(m, _)| m.as_str()).collect();
        let v = net.ask("Jupiter", Req::get(format!("https://api.jup.ag/tokens/v2/search?query={}", list.join(",")))).await?;
        for t in v.as_array().ok_or_else(unread)?.iter().filter(|t| t["isVerified"] == json!(true)) {
            let Some((_, amount)) = some.iter().find(|(m, _)| t["id"] == m.as_str()) else { continue };
            let Some(name) = t["symbol"].as_str().and_then(coin) else { continue };
            unknown -= 1;
            out.push(Holding { coin: name, amount: *amount, usd: dec(&t["usdPrice"]).ok().and_then(|p| p.checked_mul(*amount)) });
        }
    }
    out.sort_by(|a, b| b.usd.cmp(&a.usd).then_with(|| a.coin.cmp(&b.coin)));
    Ok((out, unknown))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn addresses_are_told_apart_and_checked() {
        let chain = |t: &str| read_address(t, None).map(|(c, _)| c).ok();
        assert_eq!(chain("EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v"), Some(Chain::Solana));
        // The standards' own examples.
        assert_eq!(chain("BC1QW508D6QEJXTDG4Y5R3ZARVARY0C5XW7KV8F3T4"), Some(Chain::Bitcoin));
        assert_eq!(chain("bc1p0xlxvlhemja6c4dqv22uapctqupfhlxm9h8z3k2e72q4k9hcz7vqzk5jj0"), Some(Chain::Bitcoin));
        assert_eq!(chain("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa"), Some(Chain::Bitcoin));
        assert_eq!(chain("0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48"), Some(Chain::Ethereum));
        assert_eq!(read_address("0xA0b86991c6218b36c1d19D4a2e9Eb0cE3606eB48", Some(Chain::Base)).unwrap().0, Chain::Base);
        for bad in ["", "hello", "bc1qw508d6qejxtdg4y5r3zarvary0c5xw7kv8f3t5", "1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNb", "0xA0b8"] {
            assert_eq!(chain(bad), None, "{bad}");
        }
        assert!(read_address("1A1zP1eP5QGefi2DMPTfTL5SLmv7DivfNa", Some(Chain::Solana)).is_err());
    }

    #[test]
    fn nothing_that_opens_a_wallet_is_taken() {
        let phrase = ["word"; 12].join(" ");
        let hex = "a".repeat(64);
        // A made-up one in the format of old Bitcoin tools, from its documentation.
        for secret in [phrase.as_str(), &hex, &format!("0x{hex}"), "5HueCGU8rMjxEXxiPuD5BDku4MkFqeZyd4dZ1jvhTVqvbTLvyTJ", "xprv9s21ZrQH143K", &B58.iter().cycle().skip(1).take(88).map(|b| *b as char).collect::<String>()] {
            let said = read_address(secret, None).unwrap_err().to_string();
            assert!(said.contains("never takes") && !said.contains(secret), "{said}");
        }
    }
}

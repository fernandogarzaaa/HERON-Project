//! Exchanges, each through its official interface. One shape for all: check the key, read the amounts,
//! read past trades, and, where Heron may trade, the market's rules, one order, and what became of it.

use super::net::{dec, whole, Failed, Net, Req};
use super::{coin, Dec, Holding};
use anyhow::{anyhow, bail, Result};
use base64::{engine::general_purpose::STANDARD as B64, engine::general_purpose::URL_SAFE_NO_PAD as B64URL, Engine};
use hmac::{Hmac, Mac};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use sha2::{Digest, Sha256, Sha512};
use std::collections::HashMap;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Platform {
    Coins,
    Binance,
    /// Binance's own test network: real rules, worthless coins.
    BinanceTest,
    Kraken,
    Coinbase,
    Okx,
    Bybit,
}

/// The two that speak the same language, and what differs.
struct Dialect {
    base: &'static str,
    path: &'static str,
    quote: &'static str,
    header: &'static str,
    fee: Option<&'static str>,
}

impl Platform {
    pub const ALL: [Platform; 7] = [Platform::Coins, Platform::Binance, Platform::BinanceTest, Platform::Kraken, Platform::Coinbase, Platform::Okx, Platform::Bybit];

    pub fn name(self) -> &'static str {
        match self {
            Platform::Coins => "Coins.ph",
            Platform::Binance => "Binance",
            Platform::BinanceTest => "Binance test network",
            Platform::Kraken => "Kraken",
            Platform::Coinbase => "Coinbase",
            Platform::Okx => "OKX",
            Platform::Bybit => "Bybit",
        }
    }

    /// Whether Heron can place orders here. Elsewhere it only looks, and takes only keys that can't trade.
    pub fn trades(self) -> bool {
        self.dialect().is_some()
    }

    /// Orders here move no real money.
    pub fn pretend(self) -> bool {
        self == Platform::BinanceTest
    }

    pub fn needs_passphrase(self) -> bool {
        self == Platform::Okx
    }

    /// Where it stands in the Philippines. Read on 2 January 2027; the sources are in docs/designs/crypto.md.
    pub fn standing(self) -> &'static str {
        match self {
            Platform::Coins => "Licensed by the Philippine central bank.",
            Platform::Binance => "Not licensed in the Philippines. Its website opens again there, but its local partner was still waiting to start live tests in November 2026. If something goes wrong, you have little local protection.",
            Platform::BinanceTest => "Pretend coins on Binance's own test network.",
            Platform::Kraken | Platform::Okx | Platform::Bybit => "Not licensed in the Philippines. The Philippine SEC warned about it in August 2025.",
            Platform::Coinbase => "Not licensed in the Philippines. Internet providers there were told to block it in December 2025, so it may not answer.",
        }
    }

    fn dialect(self) -> Option<Dialect> {
        match self {
            Platform::Coins => Some(Dialect { base: "https://api.coins.xyz", path: "/openapi/v1", quote: "/openapi/quote/v1", header: "X-COINS-APIKEY", fee: Some("/openapi/v1/asset/tradeFee") }),
            Platform::Binance => Some(Dialect { base: "https://api.binance.com", path: "/api/v3", quote: "/api/v3", header: "X-MBX-APIKEY", fee: Some("/sapi/v1/asset/tradeFee") }),
            Platform::BinanceTest => Some(Dialect { base: "https://testnet.binance.vision", path: "/api/v3", quote: "/api/v3", header: "X-MBX-APIKEY", fee: None }),
            _ => None,
        }
    }

    fn spoken(self) -> Result<Dialect> {
        self.dialect().ok_or_else(|| anyhow!("Heron only looks at {}. It can't trade there.", self.name()))
    }
}

/// A key the owner made at an exchange. Printing it says only what it is.
#[derive(Clone, Serialize, Deserialize)]
pub struct Key {
    pub key: String,
    pub secret: String,
    #[serde(default)]
    pub passphrase: String,
}

impl std::fmt::Debug for Key {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Key")
    }
}

impl Key {
    pub(super) fn tidy(self, platform: Platform) -> Result<Key> {
        let key = Key { key: self.key.trim().into(), secret: self.secret.trim().replace("\\n", "\n"), passphrase: self.passphrase.trim().into() };
        if super::wallet::looks_phrase(&key.key) || super::wallet::looks_phrase(&key.secret) || super::wallet::looks_phrase(&key.passphrase) {
            bail!("That looks like a wallet's recovery phrase. Never give it to anyone, Heron included. Nothing was saved.");
        }
        if key.key.is_empty() || key.secret.is_empty() || key.key.len() > 400 || key.secret.len() > 4000 {
            bail!("Paste both the API key and its secret.");
        }
        if platform.needs_passphrase() && key.passphrase.is_empty() {
            bail!("{} also needs the passphrase you chose for this key.", platform.name());
        }
        Ok(key)
    }
}

/// What a key may do.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct May {
    pub trade: bool,
}

fn hmac256(secret: &[u8], text: &str) -> Vec<u8> {
    let mut mac = Hmac::<Sha256>::new_from_slice(secret).expect("any length");
    mac.update(text.as_bytes());
    mac.finalize().into_bytes().to_vec()
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().map(|b| format!("{b:02x}")).collect()
}

fn now_ms() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

fn encoded(params: &[(&str, String)]) -> String {
    url::form_urlencoded::Serializer::new(String::new()).extend_pairs(params).finish()
}

/// A signed request in the language of Coins.ph and Binance.
fn signed(d: &Dialect, key: &Key, method: &'static str, path: &str, params: &[(&str, String)], at: i64) -> Req {
    let mut all = params.to_vec();
    all.push(("recvWindow", "10000".into()));
    all.push(("timestamp", at.to_string()));
    let query = encoded(&all);
    let signature = hex(&hmac256(key.secret.as_bytes(), &query));
    Req { method, url: format!("{}{path}?{query}&signature={signature}", d.base), headers: vec![(d.header, key.key.clone())], body: None }
}

fn kraken(key: &Key, call: &str, params: &[(&str, String)], nonce: i64) -> Result<Req> {
    let path = format!("/0/private/{call}");
    let mut all = vec![("nonce", nonce.to_string())];
    all.extend(params.iter().cloned());
    let body = encoded(&all);
    let secret = B64.decode(&key.secret).map_err(|_| anyhow!("This is not a Kraken private key."))?;
    let mut mac = Hmac::<Sha512>::new_from_slice(&secret).expect("any length");
    mac.update(path.as_bytes());
    mac.update(&Sha256::digest(format!("{nonce}{body}")));
    let sign = B64.encode(mac.finalize().into_bytes());
    Ok(Req { method: "POST", url: format!("https://api.kraken.com{path}"), headers: vec![("API-Key", key.key.clone()), ("API-Sign", sign)], body: Some(("application/x-www-form-urlencoded", body)) })
}

fn okx(key: &Key, path: &str) -> Req {
    let at = chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true);
    let sign = B64.encode(hmac256(key.secret.as_bytes(), &format!("{at}GET{path}")));
    Req { headers: vec![("OK-ACCESS-KEY", key.key.clone()), ("OK-ACCESS-SIGN", sign), ("OK-ACCESS-TIMESTAMP", at), ("OK-ACCESS-PASSPHRASE", key.passphrase.clone())], ..Req::get(format!("https://openapi.okx.com{path}")) }
}

fn bybit(key: &Key, path: &str, query: &str) -> Req {
    let at = now_ms().to_string();
    let sign = hex(&hmac256(key.secret.as_bytes(), &format!("{at}{}10000{query}", key.key)));
    Req { headers: vec![("X-BAPI-API-KEY", key.key.clone()), ("X-BAPI-TIMESTAMP", at), ("X-BAPI-RECV-WINDOW", "10000".into()), ("X-BAPI-SIGN", sign)], ..Req::get(format!("https://api.bybit.com{path}?{query}")) }
}

fn coinbase(key: &Key, path: &str, query: &str) -> Result<Req> {
    use ed25519_dalek::Signer;
    let seed: [u8; 32] = B64.decode(key.secret.replace(['\n', ' '], "")).ok().filter(|b| b.len() == 64).and_then(|b| b[..32].try_into().ok()).ok_or_else(|| anyhow!("Make the Coinbase key with the signature type Ed25519 and paste its secret."))?;
    let now = chrono::Utc::now().timestamp();
    let part = |v: Value| B64URL.encode(v.to_string());
    let head = part(json!({"alg": "EdDSA", "typ": "JWT", "kid": key.key, "nonce": uuid::Uuid::new_v4().simple().to_string()}));
    let claims = part(json!({"sub": key.key, "iss": "cdp", "aud": ["cdp_service"], "nbf": now - 5, "exp": now + 115, "uri": format!("GET api.coinbase.com{path}")}));
    let text = format!("{head}.{claims}");
    let sign = B64URL.encode(ed25519_dalek::SigningKey::from_bytes(&seed).sign(text.as_bytes()).to_bytes());
    let query = if query.is_empty() { String::new() } else { format!("?{query}") };
    Ok(Req { headers: vec![("authorization", format!("Bearer {text}.{sign}"))], ..Req::get(format!("https://api.coinbase.com{path}{query}")) })
}

const CB: &str = "/api/v3/brokerage";

/// Ask the exchange what this key may do, and refuse one that may do too much. An answer that does not say
/// is a refusal too.
pub async fn check_key(net: &Net, platform: Platform, key: &Key) -> Result<May> {
    let who = platform.name();
    let unsure = || anyhow!("{who} did not say what this key may do, so Heron did not save it.");
    let yes = |v: &Value, k: &str| v[k].as_bool().ok_or_else(unsure);
    let (read, trade, moves, more) = match platform {
        Platform::Coins => {
            let d = platform.spoken()?;
            let v = net.ask(who, signed(&d, key, "GET", "/openapi/v1/api-keys", &[], now_ms())).await?;
            let rows = v.as_array().or_else(|| v["data"].as_array()).ok_or_else(unsure)?;
            let mine = rows.iter().find(|r| r["apiKey"].as_str().is_some_and(|k| k == key.key)).ok_or_else(unsure)?;
            let kinds: Vec<String> = mine["apiType"].as_array().ok_or_else(unsure)?.iter().filter_map(|k| k.as_str()).map(str::to_lowercase).collect();
            let (mut read, mut trade, mut moves) = (false, false, false);
            for kind in &kinds {
                match kind {
                    k if k.contains("withdraw") || k.contains("transfer") => moves = true,
                    k if k.contains("read") => read = true,
                    k if k.contains("spot") => (read, trade) = (true, true),
                    other => bail!("This key has the permission “{}”, which Heron does not know. Make one with only reading, or reading and spot trading.", other.chars().filter(|c| c.is_alphanumeric() || *c == ' ').take(40).collect::<String>()),
                }
            }
            (read, trade, moves, false)
        }
        Platform::Binance => {
            let d = platform.spoken()?;
            let v = net.ask(who, signed(&d, key, "GET", "/sapi/v1/account/apiRestrictions", &[], now_ms())).await?;
            let on = |k: &str| v[k].as_bool().unwrap_or(false);
            (yes(&v, "enableReading")?, yes(&v, "enableSpotAndMarginTrading")?, yes(&v, "enableWithdrawals")? || yes(&v, "enableInternalTransfer")?, on("enableMargin") || on("enableFutures") || on("enableVanillaOptions") || on("permitsUniversalTransfer") || on("enablePortfolioMarginTrading"))
        }
        // The test network has no such question, and nothing of worth.
        Platform::BinanceTest => {
            let d = platform.spoken()?;
            net.ask(who, signed(&d, key, "GET", "/api/v3/account", &[], now_ms())).await?;
            (true, true, false, false)
        }
        Platform::Kraken => {
            let v = net.ask(who, kraken(key, "GetApiKeyInfo", &[], now_ms())?).await?;
            let has: Vec<&str> = v["result"]["permissions"].as_array().ok_or_else(unsure)?.iter().filter_map(Value::as_str).collect();
            let any = |names: &[&str]| has.iter().any(|h| names.contains(h));
            (any(&["query-funds"]), any(&["modify-trades", "close-trades"]), any(&["withdraw-funds", "add-withdraw-address", "update-withdraw-address"]), any(&["earn-funds"]))
        }
        Platform::Coinbase => {
            let v = net.ask(who, coinbase(key, &format!("{CB}/key_permissions"), "")?).await?;
            (yes(&v, "can_view")?, yes(&v, "can_trade")?, yes(&v, "can_transfer")?, false)
        }
        Platform::Okx => {
            let v = net.ask(who, okx(key, "/api/v5/account/config")).await?;
            let perm = v["data"][0]["perm"].as_str().ok_or_else(unsure)?;
            let has = |p: &str| perm.split(',').any(|x| x.trim() == p);
            (has("read_only") || has("trade"), has("trade"), has("withdraw"), false)
        }
        Platform::Bybit => {
            let v = net.ask(who, bybit(key, "/v5/user/query-api", "")).await?;
            let r = &v["result"];
            let wallet = r["permissions"]["Wallet"].as_array().ok_or_else(unsure)?;
            let acts = whole_or(&r["readOnly"]).ok_or_else(unsure)? == 0;
            (true, acts, acts && !wallet.is_empty(), false)
        }
    };
    if moves {
        bail!("This key can move coins out of your account. Heron does not take such keys. Make a new one at {who} without withdrawals or transfers, and delete this one.");
    }
    if more {
        bail!("This key can do more than Heron needs, such as borrowing, futures or moving coins between accounts. Make one at {who} with only reading{}.", if platform.trades() { ", or reading and spot trading" } else { "" });
    }
    if trade && !platform.trades() {
        bail!("Heron only looks at {who}, so give it a key that can't trade. Make a read-only one there.");
    }
    if !read {
        bail!("This key can't read your account. Switch on reading for it at {who}.");
    }
    Ok(May { trade })
}

fn whole_or(v: &Value) -> Option<i64> {
    v.as_i64().or_else(|| v.as_str()?.parse().ok())
}

/// What is in the account. Amounts of nothing are left out.
pub async fn holdings(net: &Net, platform: Platform, key: &Key) -> Result<Vec<Holding>> {
    let who = platform.name();
    let unread = || anyhow!("{who}: the answer could not be read.");
    let mut out: Vec<Holding> = vec![];
    let mut put = |name: &str, amount: Dec, usd: Option<Dec>| {
        let Some(coin) = coin(name).filter(|_| amount > Dec::ZERO) else { return };
        match out.iter_mut().find(|h| h.coin == coin) {
            Some(h) => {
                h.amount += amount;
                h.usd = h.usd.zip(usd).map(|(a, b)| a + b);
            }
            None => out.push(Holding { coin, amount, usd }),
        }
    };
    match platform {
        Platform::Coins | Platform::Binance | Platform::BinanceTest => {
            let d = platform.spoken()?;
            let v = net.ask(who, signed(&d, key, "GET", &format!("{}/account", d.path), &[], now_ms())).await?;
            let rows = v["balances"].as_array().ok_or_else(unread)?;
            let held: Vec<(&str, Dec)> = rows.iter().filter_map(|b| Some((b["asset"].as_str()?, dec(&b["free"]).ok()? + dec(&b["locked"]).ok()?))).filter(|(_, n)| *n > Dec::ZERO).collect();
            let prices = prices(net, platform).await.unwrap_or_default();
            for (name, n) in held {
                put(name, n, worth(name, &prices).map(|p| p * n));
            }
        }
        Platform::Kraken => {
            let v = net.ask(who, kraken(key, "Balance", &[], now_ms())?).await?;
            let rows = v["result"].as_object().ok_or_else(unread)?;
            let held: Vec<(String, Dec)> = rows.iter().filter_map(|(k, n)| Some((kraken_coin(k), dec(n).ok()?))).filter(|(_, n)| *n > Dec::ZERO).collect();
            let prices = if held.is_empty() { HashMap::new() } else { prices(net, platform).await.unwrap_or_default() };
            for (name, n) in &held {
                put(name, *n, worth(name, &prices).map(|p| p * n));
            }
        }
        Platform::Coinbase => {
            let mut cursor = String::new();
            let mut held = vec![];
            for _ in 0..10 {
                let v = net.ask(who, coinbase(key, &format!("{CB}/accounts"), &encoded(&[("limit", "250".into()), ("cursor", cursor.clone())]))?).await?;
                for a in v["accounts"].as_array().ok_or_else(unread)? {
                    let n = dec(&a["available_balance"]["value"]).unwrap_or_default() + dec(&a["hold"]["value"]).unwrap_or_default();
                    if let Some(name) = a["currency"].as_str().filter(|_| n > Dec::ZERO) {
                        held.push((name.to_string(), n));
                    }
                }
                cursor = v["cursor"].as_str().unwrap_or("").to_string();
                if v["has_next"] != json!(true) || cursor.is_empty() {
                    break;
                }
            }
            let prices = if held.is_empty() { HashMap::new() } else { prices(net, platform).await.unwrap_or_default() };
            for (name, n) in &held {
                put(name, *n, worth(name, &prices).map(|p| p * n));
            }
        }
        Platform::Okx => {
            let v = net.ask(who, okx(key, "/api/v5/account/balance")).await?;
            for c in v["data"][0]["details"].as_array().ok_or_else(unread)? {
                put(c["ccy"].as_str().unwrap_or(""), dec(&c["eq"]).unwrap_or_default(), dec(&c["eqUsd"]).ok());
            }
        }
        Platform::Bybit => {
            let v = net.ask(who, bybit(key, "/v5/account/wallet-balance", "accountType=UNIFIED")).await?;
            for c in v["result"]["list"][0]["coin"].as_array().ok_or_else(unread)? {
                put(c["coin"].as_str().unwrap_or(""), dec(&c["walletBalance"]).unwrap_or_default(), dec(&c["usdValue"]).ok());
            }
        }
    }
    out.sort_by(|a, b| b.usd.cmp(&a.usd).then_with(|| a.coin.cmp(&b.coin)));
    Ok(out)
}

/// Kraken's own names for a few old coins, and its marks for staked ones.
fn kraken_coin(raw: &str) -> String {
    let name = raw.split('.').next().unwrap_or(raw);
    match name {
        "XXBT" | "XBT" => "BTC",
        "XXDG" | "XDG" => "DOGE",
        "XETH" => "ETH",
        "XXRP" => "XRP",
        "XLTC" => "LTC",
        "XXLM" => "XLM",
        "XETC" => "ETC",
        "XZEC" => "ZEC",
        "XXMR" => "XMR",
        "ZUSD" => "USD",
        "ZEUR" => "EUR",
        "ZGBP" => "GBP",
        other => other,
    }
    .to_string()
}

/// Every price an exchange has, by pair without a sign between ("BTCUSDT"). Needs no key.
pub async fn prices(net: &Net, platform: Platform) -> Result<HashMap<String, Dec>> {
    let who = platform.name();
    Ok(match platform {
        Platform::Coins | Platform::Binance | Platform::BinanceTest => {
            let d = platform.spoken()?;
            let v = net.ask(who, Req::get(format!("{}{}/ticker/price", d.base, d.quote))).await?;
            v.as_array().into_iter().flatten().filter_map(|t| Some((t["symbol"].as_str()?.to_string(), dec(&t["price"]).ok()?))).collect()
        }
        Platform::Kraken => {
            let v = net.ask(who, Req::get("https://api.kraken.com/0/public/Ticker")).await?;
            v["result"].as_object().into_iter().flatten().filter_map(|(k, t)| {
                let (base, quote) = ["ZUSD", "USDT", "USDC", "USD"].iter().find_map(|q| k.strip_suffix(q).map(|b| (b, q.trim_start_matches('Z'))))?;
                Some((format!("{}{quote}", kraken_coin(base)), dec(&t["c"][0]).ok()?))
            }).collect()
        }
        Platform::Coinbase => {
            let v = net.ask(who, Req::get(format!("https://api.coinbase.com{CB}/market/products"))).await?;
            v["products"].as_array().into_iter().flatten().filter_map(|t| Some((t["product_id"].as_str()?.replace('-', ""), dec(&t["price"]).ok()?))).collect()
        }
        Platform::Okx | Platform::Bybit => HashMap::new(),
    })
}

/// What one of a coin is worth in US dollars. A stablecoin counts as one dollar.
pub fn worth(coin: &str, prices: &HashMap<String, Dec>) -> Option<Dec> {
    if matches!(coin, "USD" | "USDT" | "USDC" | "FDUSD") {
        return Some(Dec::ONE);
    }
    let direct = ["USDT", "USDC", "USD", "FDUSD"].iter().find_map(|q| prices.get(&format!("{coin}{q}")).copied());
    let turned = || prices.get(&format!("USDT{coin}")).filter(|p| **p > Dec::ZERO).map(|p| Dec::ONE / p);
    let by_peso = || Some(prices.get(&format!("{coin}PHP"))? / prices.get("USDTPHP").filter(|p| **p > Dec::ZERO)?);
    direct.or_else(turned).or_else(by_peso).filter(|p| *p > Dec::ZERO)
}

/// A trade the exchange has on record.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Past {
    pub at: i64,
    pub pair: String,
    pub buy: bool,
    pub amount: Dec,
    pub price: Dec,
    pub fee: String,
}

fn past(v: &Value, at: i64, pair: &str, buy: bool, [amount, price, fee]: [&str; 3], fee_in: &str) -> Option<Past> {
    let pair: String = pair.chars().filter(|c| c.is_ascii_alphanumeric() || "-/".contains(*c)).take(24).collect();
    let fee = dec(&v[fee]).map(|f| format!("{} {}", super::show(f.abs()), coin(fee_in).unwrap_or_default()).trim().to_string()).unwrap_or_default();
    Some(Past { at, pair, buy, amount: dec(&v[amount]).ok()?, price: dec(&v[price]).ok()?, fee })
}

/// The newest trades, the newest first. Coins.ph and Binance answer for one pair at a time, so there the
/// coins in the account are asked about.
pub async fn history(net: &Net, platform: Platform, key: &Key, held: &[Holding]) -> Result<Vec<Past>> {
    let who = platform.name();
    let list = |v: &Value| v.as_array().cloned().unwrap_or_default();
    let text = |v: &Value, k: &str| v[k].as_str().unwrap_or("").to_string();
    let when = |s: &str| chrono::DateTime::parse_from_rfc3339(s).map_or(0, |t| t.timestamp());
    let mut out: Vec<Past> = match platform {
        Platform::Coins | Platform::Binance | Platform::BinanceTest => {
            let d = platform.spoken()?;
            let known = prices(net, platform).await?;
            let quotes: &[&str] = if platform == Platform::Coins { &["PHP", "USDT"] } else { &["USDT", "USDC"] };
            let mut pairs: Vec<String> = vec![];
            for h in held {
                pairs.extend(quotes.iter().map(|q| format!("{}{q}", h.coin)).filter(|p| known.contains_key(p)));
            }
            pairs.truncate(12);
            let mut all = vec![];
            for pair in pairs {
                let v = net.ask(who, signed(&d, key, "GET", &format!("{}/myTrades", d.path), &[("symbol", pair.clone()), ("limit", "50".into())], now_ms())).await?;
                all.extend(list(&v).iter().filter_map(|t| past(t, whole(&t["time"]) / 1000, &pair, t["isBuyer"].as_bool()?, ["qty", "price", "commission"], t["commissionAsset"].as_str().unwrap_or(""))));
            }
            all
        }
        Platform::Kraken => {
            let v = net.ask(who, kraken(key, "TradesHistory", &[], now_ms())?).await?;
            v["result"]["trades"].as_object().into_iter().flatten().filter_map(|(_, t)| past(t, whole(&t["time"]), &text(t, "pair"), t["type"] == "buy", ["vol", "price", "fee"], "")).collect()
        }
        Platform::Coinbase => {
            let v = net.ask(who, coinbase(key, &format!("{CB}/orders/historical/fills"), "limit=100")?).await?;
            list(&v["fills"]).iter().filter_map(|t| past(t, when(&text(t, "trade_time")), &text(t, "product_id"), t["side"] == "BUY", ["size", "price", "commission"], "")).collect()
        }
        Platform::Okx => {
            let v = net.ask(who, okx(key, "/api/v5/trade/fills-history?instType=SPOT")).await?;
            list(&v["data"]).iter().filter_map(|t| past(t, whole(&t["ts"]) / 1000, &text(t, "instId"), t["side"] == "buy", ["fillSz", "fillPx", "fee"], &text(t, "feeCcy"))).collect()
        }
        Platform::Bybit => {
            let v = net.ask(who, bybit(key, "/v5/execution/list", "category=spot&limit=100")).await?;
            list(&v["result"]["list"]).iter().filter_map(|t| past(t, whole(&t["execTime"]) / 1000, &text(t, "symbol"), t["side"] == "Buy", ["execQty", "execPrice", "execFee"], &text(t, "feeCurrency"))).collect()
        }
    };
    out.sort_by_key(|p| std::cmp::Reverse(p.at));
    out.truncate(200);
    Ok(out)
}

/// What a market asks of an order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rules {
    pub pair: String,
    pub coin: String,
    pub quote: String,
    pub tick: Dec,
    pub step: Dec,
    pub least: Dec,
    pub most: Dec,
    pub least_value: Dec,
}

pub async fn rules(net: &Net, platform: Platform, coin: &str, quote: &str) -> Result<Rules> {
    let d = platform.spoken()?;
    let (who, pair) = (platform.name(), format!("{coin}{quote}"));
    let none = || anyhow!("{who} has no market for {coin} against {quote}.");
    let v = match net.send(Req::get(format!("{}{}/exchangeInfo?symbol={pair}", d.base, d.path))).await {
        Ok(v) => v,
        Err(Failed::Refused { status: 400, .. }) => return Err(none()),
        Err(why) => bail!("{who}: {why}."),
    };
    let s = v["symbols"].as_array().into_iter().flatten().find(|s| s["symbol"] == pair.as_str()).ok_or_else(none)?;
    if s["baseAsset"] != coin || s["quoteAsset"] != quote {
        return Err(none());
    }
    if !matches!(s["status"].as_str().map(str::to_ascii_uppercase).as_deref(), Some("TRADING")) {
        bail!("{who} has paused trading for {coin} against {quote}.");
    }
    let filters = s["filters"].as_array().cloned().unwrap_or_default();
    let of = |kind: &str, field: &str| filters.iter().find(|f| f["filterType"] == kind).and_then(|f| dec(&f[field]).ok());
    let (Some(tick), Some(step)) = (of("PRICE_FILTER", "tickSize").filter(|n| *n > Dec::ZERO), of("LOT_SIZE", "stepSize").filter(|n| *n > Dec::ZERO)) else {
        bail!("{who} did not give the rules for this market, so Heron can't work out an order.");
    };
    Ok(Rules { tick, step, least: of("LOT_SIZE", "minQty").unwrap_or_default(), most: of("LOT_SIZE", "maxQty").unwrap_or(Dec::MAX), least_value: of("NOTIONAL", "minNotional").or_else(|| of("MIN_NOTIONAL", "minNotional")).unwrap_or_default(), pair, coin: coin.into(), quote: quote.into() })
}

/// What the exchange takes of an order that is filled at once, as a fraction. None when it does not say.
pub async fn fee(net: &Net, platform: Platform, key: &Key, pair: &str) -> Result<Option<Dec>> {
    let d = platform.spoken()?;
    let Some(path) = d.fee else { return Ok(Some(Dec::ZERO)) };
    let v = net.ask(platform.name(), signed(&d, key, "GET", path, &[("symbol", pair.into())], now_ms())).await?;
    let row = v.as_array().and_then(|rows| rows.iter().find(|r| r["symbol"] == pair)).cloned().unwrap_or(v);
    Ok(dec(&row["takerCommission"]).ok().filter(|f| *f >= Dec::ZERO && *f < Dec::new(5, 2)))
}

/// One order: at this price or better, now or not at all. Nothing is left open at the exchange.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Order {
    pub id: String,
    pub pair: String,
    pub buy: bool,
    pub amount: Dec,
    pub price: Dec,
}

/// What became of an order.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Filled {
    pub amount: Dec,
    /// Money paid or received for it, without the fee.
    pub money: Dec,
    /// Nothing more will happen to it.
    pub done: bool,
}

fn filled(v: &Value) -> Filled {
    let n = |k: &str| dec(&v[k]).unwrap_or_default();
    let money = n("cummulativeQuoteQty").max(n("cumulativeQuoteQty"));
    Filled { amount: n("executedQty"), money, done: !matches!(v["status"].as_str(), None | Some("NEW" | "PARTIALLY_FILLED" | "PENDING_NEW")) }
}

pub async fn place(net: &Net, platform: Platform, key: &Key, o: &Order) -> std::result::Result<Filled, Failed> {
    let d = platform.dialect().ok_or(Failed::NotSent)?;
    let params = [
        ("symbol", o.pair.clone()), ("side", if o.buy { "BUY" } else { "SELL" }.into()), ("type", "LIMIT".into()), ("timeInForce", "IOC".into()),
        ("quantity", o.amount.normalize().to_string()), ("price", o.price.normalize().to_string()), ("newClientOrderId", o.id.clone()), ("newOrderRespType", "FULL".into()),
    ];
    net.send(signed(&d, key, "POST", &format!("{}/order", d.path), &params, now_ms())).await.map(|v| filled(&v))
}

/// Ask what became of an order that got no clear answer. `None`: the exchange does not know it.
pub async fn find(net: &Net, platform: Platform, key: &Key, o: &Order) -> std::result::Result<Option<Filled>, Failed> {
    let d = platform.dialect().ok_or(Failed::NotSent)?;
    match net.send(signed(&d, key, "GET", &format!("{}/order", d.path), &[("symbol", o.pair.clone()), ("origClientOrderId", o.id.clone())], now_ms())).await {
        Ok(v) => Ok(Some(filled(&v))),
        Err(Failed::Refused { code, .. }) if code == "-2013" => Ok(None),
        Err(why) => Err(why),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(secret: &str) -> Key {
        Key { key: "k".into(), secret: secret.into(), passphrase: "p".into() }
    }

    #[test]
    fn signatures_match_the_documented_examples() {
        // Binance's own example.
        let text = "symbol=LTCBTC&side=BUY&type=LIMIT&timeInForce=GTC&quantity=1&price=0.1&recvWindow=5000&timestamp=1499827319559";
        assert_eq!(hex(&hmac256(b"NhqPtmdSJYdKjVHjA7PZj4Mge3R5YNiP1e3UZjInClVN65XAbvqqM6A7H5fATj0j", text)), "c8db56825ae71d6d79447849e617115f4a920fa2acdcab2b053c4b2838bd6b71");
        // Kraken's own example.
        let k = key("kQH5HW/8p1uGOVjbgWA7FunAmGO8lsSUXNsu3eow76sz84Q18fWxnyRzBHCd3pd5nE9qa99HAZtuZuj6F1huXg==");
        let p = [("ordertype", "limit".to_string()), ("pair", "XBTUSD".into()), ("price", "37500".into()), ("type", "buy".into()), ("volume", "1.25".into())];
        let r = kraken(&k, "AddOrder", &p, 1616492376594).unwrap();
        assert_eq!(r.headers[1].1, "4/dpxb3iT4tp/ZCVEwSnEsLxx0bqyhLpdfOpc6fn7OR8+UClSV5n9E6aSS8MPtnRfp32bAb0nmbRn6H8ndwLUQ==");
    }

    #[test]
    fn coinbase_tokens_are_signed_by_the_key() {
        use ed25519_dalek::Verifier;
        let sk = ed25519_dalek::SigningKey::from_bytes(&[7; 32]);
        let secret = B64.encode([sk.to_bytes(), sk.verifying_key().to_bytes()].concat());
        let r = coinbase(&key(&secret), "/api/v3/brokerage/accounts", "limit=250").unwrap();
        let token = r.headers[0].1.strip_prefix("Bearer ").unwrap();
        let (text, sign) = token.rsplit_once('.').unwrap();
        sk.verifying_key().verify(text.as_bytes(), &ed25519_dalek::Signature::from_slice(&B64URL.decode(sign).unwrap()).unwrap()).unwrap();
        let claims: Value = serde_json::from_slice(&B64URL.decode(text.split('.').nth(1).unwrap()).unwrap()).unwrap();
        assert_eq!(claims["uri"], "GET api.coinbase.com/api/v3/brokerage/accounts", "without the query");
        assert!(coinbase(&key("-----BEGIN EC PRIVATE KEY-----"), "/x", "").is_err());
    }

    #[test]
    fn a_key_is_never_printed() {
        assert_eq!(format!("{:?}", key("hunter2")), "Key");
    }

    #[test]
    fn worth_by_dollar_peso_or_not_at_all() {
        let p: HashMap<String, Dec> = [("BTCUSDT", "60000"), ("USDTPHP", "60"), ("SLPPHP", "0.12")].into_iter().map(|(k, v)| (k.to_string(), v.parse().unwrap())).collect();
        let d = |s: &str| Some(s.parse::<Dec>().unwrap());
        assert_eq!((worth("BTC", &p), worth("SLP", &p), worth("USDT", &p), worth("NOPE", &p)), (d("60000"), d("0.002"), d("1"), None));
        assert_eq!(worth("PHP", &p).unwrap().round_dp(4), "0.0167".parse().unwrap());
    }
}

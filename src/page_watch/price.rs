//! Finding prices on a page. First the data shops publish for search engines, then prices in the text.

use super::re;
use regex::Regex;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::sync::OnceLock;

const MAX_FOUND: usize = 24;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Price {
    pub amount: f64,
    /// A code ("EUR"), or a sign several currencies share ("$", "¥", "kr"), or empty.
    #[serde(default)]
    pub currency: String,
}

/// Which of a page's prices to follow: by where it was found and the words in front of it, so it is
/// found again after the amount, or anything elsewhere on the page, has changed.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Pick {
    pub from: From,
    pub label: String,
    /// Among prices with the same words in front.
    #[serde(default)]
    pub nth: usize,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum From {
    /// The page's own "this is the price" tag.
    Tag,
    /// Product data for search engines.
    Data,
    Text,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Found {
    #[serde(flatten)]
    pub price: Price,
    pub pick: Pick,
}

impl Price {
    pub fn same_currency(&self, other: &str) -> bool {
        let shared = |sign: &str, code: &str| match sign {
            "$" => matches!(code, "USD" | "CAD" | "AUD" | "NZD" | "SGD" | "HKD" | "MXN" | "TWD" | "BRL"),
            "¥" => matches!(code, "JPY" | "CNY"),
            "kr" => matches!(code, "SEK" | "NOK" | "DKK" | "ISK"),
            _ => false,
        };
        self.currency == other || self.currency.is_empty() || other.is_empty() || shared(&self.currency, other) || shared(other, &self.currency)
    }

    pub fn show(&self) -> String {
        let decimals = if matches!(self.currency.as_str(), "JPY" | "KRW" | "VND" | "¥") {
            0
        } else if ((self.amount * 100.0).round() / 100.0 - self.amount).abs() > 1e-6 {
            3
        } else {
            2
        };
        let digits = format!("{:.decimals$}", self.amount);
        let (whole, part) = digits.split_once('.').map(|(w, p)| (w, format!(".{p}"))).unwrap_or((&digits, String::new()));
        let mut grouped = String::new();
        for (i, c) in whole.chars().enumerate() {
            if i > 0 && (whole.len() - i) % 3 == 0 {
                grouped.push(',');
            }
            grouped.push(c);
        }
        let number = format!("{grouped}{part}");
        match SIGNS.iter().find(|(sign, code)| *code == self.currency && !sign.chars().all(char::is_alphabetic)) {
            Some((sign, _)) => format!("{sign}{number}"),
            None if self.currency.is_empty() => number,
            None => format!("{number} {}", self.currency),
        }
    }
}

/// Signs and what they mean. A sign several currencies share stands for itself.
const SIGNS: &[(&str, &str)] = &[
    ("US$", "USD"), ("CA$", "CAD"), ("C$", "CAD"), ("AU$", "AUD"), ("A$", "AUD"), ("NZ$", "NZD"), ("HK$", "HKD"), ("S$", "SGD"), ("MX$", "MXN"), ("NT$", "TWD"), ("R$", "BRL"),
    ("$", "$"), ("€", "EUR"), ("£", "GBP"), ("¥", "¥"), ("₱", "PHP"), ("₹", "INR"), ("₩", "KRW"), ("₫", "VND"), ("₺", "TRY"), ("₪", "ILS"), ("zł", "PLN"), ("Rp", "IDR"), ("RM", "MYR"), ("kr", "kr"),
];
const CODES: &[&str] = &["USD", "EUR", "GBP", "PHP", "JPY", "CNY", "INR", "KRW", "CAD", "AUD", "NZD", "HKD", "SGD", "MXN", "BRL", "CHF", "SEK", "NOK", "DKK", "PLN", "CZK", "HUF", "TRY", "ILS", "IDR", "MYR", "THB", "VND", "ZAR", "AED", "SAR", "TWD"];

fn currency(raw: &str) -> String {
    let raw = raw.trim();
    if let Some((_, code)) = SIGNS.iter().find(|(sign, _)| sign.eq_ignore_ascii_case(raw)) {
        return code.to_string();
    }
    let upper = raw.to_uppercase();
    match upper.as_str() {
        "DOLLAR" | "DOLLARS" => "$".into(),
        "EURO" | "EUROS" => "EUR".into(),
        "POUND" | "POUNDS" => "GBP".into(),
        "PESO" | "PESOS" => String::new(),
        "YEN" => "JPY".into(),
        _ if upper.len() == 3 && upper.chars().all(|c| c.is_ascii_uppercase()) => upper,
        _ => String::new(),
    }
}

/// "1,299.00", "1.299,00", "1 299" or "49,9" as a number. One separator with three digits after it
/// groups thousands, unless the number starts with a zero.
fn number(raw: &str) -> Option<f64> {
    let s: String = raw.chars().filter(|c| !c.is_whitespace() && !matches!(c, '\'' | '’')).collect();
    let last = s.rfind(['.', ',']);
    let plain = match last {
        None => s,
        Some(at) => {
            let sep = s.as_bytes()[at] as char;
            let other = if sep == '.' { ',' } else { '.' };
            let after = s.len() - at - 1;
            let groups = !s.contains(other) && (s.matches(sep).count() > 1 || (after == 3 && !s.starts_with('0')));
            let digits = |t: &str| t.chars().filter(char::is_ascii_digit).collect::<String>();
            if groups { digits(&s) } else { format!("{}.{}", digits(&s[..at]), &s[at + 1..]) }
        }
    };
    amount(plain.parse().ok()?)
}

fn amount(n: f64) -> Option<f64> {
    (n.is_finite() && n > 0.0 && n < 1e12).then(|| (n * 1000.0).round() / 1000.0)
}

/// A price in published data: a JSON number, or text that follows JSON's own rule for decimals.
fn data_amount(v: &Value) -> Option<f64> {
    match v {
        Value::Number(n) => amount(n.as_f64()?),
        Value::String(s) => match s.trim().parse::<f64>() {
            Ok(n) => amount(n),
            Err(_) => in_text(s).into_iter().next().map(|(_, p)| p.amount).or_else(|| number(s)),
        },
        _ => None,
    }
}

/// Every price in a line, with where it starts.
fn in_text(line: &str) -> Vec<(usize, Price)> {
    static MONEY: OnceLock<Regex> = OnceLock::new();
    let money = MONEY.get_or_init(|| {
        let codes = CODES.join("|");
        let number = r"\d{1,3}(?:[.,'’ \u{a0}\u{202f}]\d{3})+(?:[.,]\d{1,2})?\b|\d+(?:[.,]\d{1,3})?\b";
        let before = format!(r"US\$|CA\$|C\$|AU\$|A\$|NZ\$|HK\$|S\$|MX\$|NT\$|R\$|\$|€|£|¥|₱|₹|₩|₫|₺|₪|\bRp\.?|\bRM|\b(?:{codes})");
        let after = format!(r"€|£|₫|₺|zł|kr\b|(?:{codes})\b");
        Regex::new(&format!(r"(?:({before})\s?({number}))|(?:({number})\s?({after}))")).expect("a fixed pattern")
    });
    money
        .captures_iter(line)
        .filter_map(|c| {
            let (sign, digits) = c.get(1).zip(c.get(2)).or_else(|| c.get(4).zip(c.get(3)))?;
            Some((c.get(0)?.start(), Price { amount: number(digits.as_str())?, currency: currency(sign.as_str().trim_end_matches('.')) }))
        })
        .collect()
}

/// A price someone typed: "$50", "50 dollars", "1.299,00 €" or "50".
pub fn typed(raw: &str) -> Option<Price> {
    static PLAIN: OnceLock<Regex> = OnceLock::new();
    let raw = raw.trim().trim_end_matches(['.', ',', '!', '?']);
    if let Some((_, price)) = in_text(raw).into_iter().next() {
        return Some(price);
    }
    let c = re(&PLAIN, r"^(\d[\d.,]*)\s*([A-Za-z]*)").captures(raw)?;
    Some(Price { amount: number(c[1].trim_end_matches(['.', ',']))?, currency: currency(&c[2]) })
}

pub fn unescape(s: &str) -> String {
    s.replace("&quot;", "\"").replace("&#39;", "'").replace("&#x27;", "'").replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&euro;", "€").replace("&pound;", "£").replace("&amp;", "&")
}

fn attribute(tag: &str, name: &str) -> Option<String> {
    static ATTR: OnceLock<Regex> = OnceLock::new();
    re(&ATTR, r#"(?s)([A-Za-z][\w:-]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#)
        .captures_iter(tag)
        .find(|c| c[1].eq_ignore_ascii_case(name))
        .and_then(|c| c.get(2).or(c.get(3)).or(c.get(4)).map(|m| unescape(m.as_str())))
}

/// The words a price is recognised by: without digits, which may change, and not too long.
fn label(raw: &str) -> String {
    let (clean, _) = crate::hidden_text::strip(raw);
    let words: String = clean.chars().map(|c| if c.is_control() || c.is_numeric() { ' ' } else { c }).collect();
    let words = words.split_whitespace().collect::<Vec<_>>().join(" ");
    let from = words.chars().count().saturating_sub(60);
    words.chars().skip(from).collect::<String>().trim().to_string()
}

pub fn find(html: &str, lines: &[String]) -> Vec<Found> {
    let mut out: Vec<Found> = vec![];
    let mut add = |price: Price, from: From, words: &str| {
        let label = label(words);
        // The same price published twice under one name is one price.
        if from != From::Text && out.iter().any(|f| f.pick.from == from && f.pick.label == label && f.price == price) {
            return;
        }
        let nth = out.iter().filter(|f| f.pick.from == from && f.pick.label == label).count();
        if out.len() < MAX_FOUND {
            out.push(Found { price, pick: Pick { from, label, nth } });
        }
    };
    if !html.is_empty() {
        if let Some(price) = tagged(html) {
            add(price, From::Tag, "");
        }
        for (price, name) in published(html) {
            add(price, From::Data, &name);
        }
    }
    for (i, line) in lines.iter().enumerate() {
        for (at, price) in in_text(line) {
            // "Now only" on the same line, else the closest line above that has words in it.
            let before = [&line[..at]].into_iter().chain(lines[..i].iter().rev().take(4).map(String::as_str)).find(|l| label(l).chars().any(char::is_alphabetic)).unwrap_or("");
            add(price, From::Text, before);
        }
    }
    out
}

/// `<meta property="product:price:amount">`, or an `itemprop="price"` element.
fn tagged(html: &str) -> Option<Price> {
    static META: OnceLock<Regex> = OnceLock::new();
    static ITEM: OnceLock<Regex> = OnceLock::new();
    let (mut amount, mut code) = (None, String::new());
    for tag in re(&META, r"(?is)<meta\b[^>]*>").find_iter(html) {
        let Some(name) = attribute(tag.as_str(), "property").or_else(|| attribute(tag.as_str(), "name")) else { continue };
        let Some(content) = attribute(tag.as_str(), "content") else { continue };
        match name.to_lowercase().as_str() {
            "product:price:amount" | "og:price:amount" if amount.is_none() => amount = data_amount(&Value::String(content)),
            "product:price:currency" | "og:price:currency" if code.is_empty() => code = currency(&content),
            _ => {}
        }
    }
    if let Some(amount) = amount {
        return Some(Price { amount, currency: code });
    }
    let (mut amount, mut code) = (None, String::new());
    for c in re(&ITEM, r#"(?is)<[a-z][a-z0-9]*\b[^>]*\bitemprop\s*=\s*["']?(price|pricecurrency)\b[^>]*>([^<]*)"#).captures_iter(html) {
        let value = attribute(&c[0], "content").unwrap_or_else(|| unescape(&c[2]));
        if c[1].eq_ignore_ascii_case("price") {
            if amount.is_none() {
                amount = data_amount(&Value::String(value.clone()));
                if let Some((_, p)) = in_text(&value).into_iter().next().filter(|_| code.is_empty()) {
                    code = p.currency;
                }
            }
        } else if code.is_empty() || !CODES.contains(&code.as_str()) {
            code = currency(&value);
        }
    }
    amount.map(|amount| Price { amount, currency: code })
}

/// Offers in the page's JSON-LD, each with the name of what it is for.
fn published(html: &str) -> Vec<(Price, String)> {
    static LD: OnceLock<Regex> = OnceLock::new();
    let mut out = vec![];
    for c in re(&LD, r#"(?is)<script\b[^>]*application/ld\+json[^>]*>(.*?)</script>"#).captures_iter(html) {
        if let Ok(v) = serde_json::from_str::<Value>(c[1].trim()) {
            offers(&v, "", "", &mut out);
        }
    }
    out
}

fn offers(v: &Value, name: &str, code: &str, out: &mut Vec<(Price, String)>) {
    match v {
        Value::Array(items) => items.iter().for_each(|i| offers(i, name, code, out)),
        Value::Object(o) => {
            let text = |k: &str| o.get(k).and_then(Value::as_str).filter(|s| !s.trim().is_empty());
            let name = text("name").unwrap_or(name);
            let own = text("priceCurrency").map(currency);
            let code = own.as_deref().unwrap_or(code);
            let priced = o.get("price").or_else(|| o.get("lowPrice")).and_then(data_amount);
            if let Some(amount) = priced {
                if out.len() < MAX_FOUND {
                    out.push((Price { amount, currency: code.to_string() }, name.to_string()));
                }
                return;
            }
            // serde_json refuses input nested deeper than 128 levels, so this ends.
            o.values().filter(|v| v.is_object() || v.is_array()).for_each(|v| offers(v, name, code, out));
        }
        _ => {}
    }
}

/// The price a watch follows. Without a choice by the owner it is the page's own tag, or the only
/// price there is; when several would do, Heron does not guess.
pub fn choose<'a>(found: &'a [Found], pick: Option<&Pick>) -> Result<&'a Found, &'static str> {
    if let Some(pick) = pick {
        return found.iter().find(|f| f.pick == *pick).ok_or("the price it was following is no longer on the page");
    }
    for from in [From::Tag, From::Data, From::Text] {
        let mut of = found.iter().filter(|f| f.pick.from == from);
        if let Some(first) = of.next() {
            return if of.all(|f| f.price == first.price) { Ok(first) } else { Err("the page shows several prices, and Heron does not guess which one you mean. Set this watch up again from Schedules or Reminders with \"Watch a page\", where you can pick the price") };
        }
    }
    Err("no price was found on the page")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn p(amount: f64, currency: &str) -> Price {
        Price { amount, currency: currency.into() }
    }

    #[test]
    fn numbers_are_read_the_way_people_write_them() {
        for (raw, want) in [("1,299.00", 1299.0), ("1.299,00", 1299.0), ("1 299", 1299.0), ("1\u{202f}299,50", 1299.5), ("49,9", 49.9), ("49.99", 49.99), ("1.299", 1299.0), ("0.999", 0.999), ("1,234,567", 1234567.0), ("3.459", 3459.0), ("12", 12.0)] {
            assert_eq!(number(raw), Some(want), "{raw}");
        }
        assert_eq!(number("0"), None);
    }

    #[test]
    fn prices_are_found_in_text_and_nothing_else_is() {
        let all = |s: &str| in_text(s).into_iter().map(|(_, p)| p).collect::<Vec<_>>();
        assert_eq!(all("Was $1,299.00, now $999"), [p(1299.0, "$"), p(999.0, "$")]);
        assert_eq!(all("Preis: 1.299,00 € inkl. MwSt."), [p(1299.0, "EUR")]);
        assert_eq!(all("₱2,499 or PHP 2,600"), [p(2499.0, "PHP"), p(2600.0, "PHP")]);
        assert_eq!(all("CA$20 and 30 USD"), [p(20.0, "CAD"), p(30.0, "USD")]);
        assert_eq!(all("ARM 64 has 128 GB, 4.5 stars, 2024-12-24"), []);
        assert_eq!(typed("50"), Some(p(50.0, "")));
        assert_eq!(typed("50 dollars"), Some(p(50.0, "$")));
        assert_eq!(typed("$1,000."), Some(p(1000.0, "$")));
        assert_eq!(typed("cheap"), None);
    }

    #[test]
    fn money_is_shown_plainly_and_shared_signs_match_their_codes() {
        assert_eq!((p(1299.5, "USD").show(), p(1299.0, "JPY").show(), p(20.0, "CHF").show(), p(3.459, "").show(), p(5.0, "EUR").show()), ("US$1,299.50".into(), "1,299 JPY".into(), "20.00 CHF".into(), "3.459".into(), "€5.00".into()));
        assert!(p(1.0, "$").same_currency("USD") && p(1.0, "CAD").same_currency("$") && p(1.0, "").same_currency("EUR"));
        assert!(!p(1.0, "$").same_currency("EUR") && !p(1.0, "USD").same_currency("CAD"));
    }

    #[test]
    fn the_pages_own_data_comes_first() {
        let html = r#"<meta content="59.90" property="product:price:amount"><meta property="product:price:currency" content="EUR">
            <script type="application/ld+json">{"@graph":[{"@type":"Product","name":"Desk lamp","offers":{"@type":"Offer","price":"59.90","priceCurrency":"EUR"}},{"@type":"Product","name":"Bulb","offers":[{"price":4,"priceCurrency":"EUR"}]}]}</script>"#;
        let lines = ["Desk lamp".to_string(), "Our price: €59.90".into(), "Free delivery over €35".into()];
        let found = find(html, &lines);
        let short: Vec<(From, &str, f64)> = found.iter().map(|f| (f.pick.from, f.pick.label.as_str(), f.price.amount)).collect();
        assert_eq!(short, [(From::Tag, "", 59.9), (From::Data, "Desk lamp", 59.9), (From::Data, "Bulb", 4.0), (From::Text, "Our price:", 59.9), (From::Text, "Free delivery over", 35.0)]);
        assert_eq!(choose(&found, None).unwrap().price, p(59.9, "EUR"));
        assert!(choose(&found[1..], None).unwrap_err().contains("several prices"));
        // The choice holds when the amount changes and a banner with another price appears.
        let pick = found[3].pick.clone();
        let later = find("", &["Save €10 today".into(), "Our price: €45".into()]);
        assert_eq!(choose(&later, Some(&pick)).unwrap().price, p(45.0, "EUR"));
        assert!(choose(&find("", &["Sold".into()]), Some(&pick)).is_err());
    }

    #[test]
    fn microdata_is_read() {
        let html = r#"<span itemprop="priceCurrency" content="GBP">£</span><span itemprop="price" content="1299.00">1,299</span>"#;
        assert_eq!(tagged(html), Some(p(1299.0, "GBP")));
        assert_eq!(tagged(r#"<b itemprop="price">$24.50</b>"#), Some(p(24.5, "$")));
        assert_eq!(tagged("<p>none</p>"), None);
    }
}

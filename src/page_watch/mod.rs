//! Page watches: "when this page changes or the price drops, do this".
//!
//! A watch is an event trigger (a row in `schedules`, its `cron` is `@page:` and a [`Watch`] as JSON).
//! The owner decides in advance what is watched and what then happens. Plain code reads the page and
//! compares it, so a check never calls the model, and nothing a page says can choose the action: it
//! can only make the condition the owner set come true. A job a watch starts runs as every triggered
//! job does, with the page as outside content, so its risky steps wait for the owner.
//!
//! `price` finds prices on a page, `state` compares one look with the last one, and `app/pages.rs`
//! does the checks on time.

pub mod price;
pub mod state;

use anyhow::{bail, Result};
use price::{Pick, Price};
use regex::Regex;
use serde::{Deserialize, Serialize};
use std::sync::OnceLock;

/// How a page trigger's stored text starts.
pub const PREFIX: &str = "@page:";
pub const DEFAULT_EVERY: u32 = 60;
/// Minutes between checks: often enough to be useful, seldom enough to be polite to the site.
pub const EVERY: std::ops::RangeInclusive<u32> = 15..=7 * 24 * 60;
/// Watches that may be on at the same time.
pub const MAX_WATCHES: usize = 50;
const MAX_TEXT: usize = 200;
/// Lines of a page that are compared, and their characters together.
const MAX_LINES: usize = 5_000;
const MAX_CHARS: usize = 200_000;
/// Fewer letters and digits than this means the page is drawn by a script Heron does not run.
const MIN_TEXT: usize = 20;

/// What has to happen on the page.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum When {
    /// Text is added or taken away. With `about`, only lines that contain those words count.
    Changes {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        about: Option<String>,
    },
    Says { text: String },
    StopsSaying { text: String },
    /// The price is `amount` or less; with `below`, less than `amount`.
    PriceAtMost {
        amount: f64,
        /// The currency the owner named, empty when they named none.
        #[serde(default, skip_serializing_if = "String::is_empty")]
        currency: String,
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        below: bool,
    },
    PriceDrops,
    PriceChanges,
}

impl When {
    pub fn about_price(&self) -> bool {
        matches!(self, When::PriceAtMost { .. } | When::PriceDrops | When::PriceChanges)
    }

    /// Whether a watch for this is normally over once it has happened.
    pub fn once_by_default(&self) -> bool {
        matches!(self, When::Says { .. } | When::StopsSaying { .. } | When::PriceAtMost { .. })
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Watch {
    pub url: String,
    pub when: When,
    /// Minutes between checks.
    #[serde(default = "default_every")]
    pub every: u32,
    /// Stop after the first time.
    #[serde(default)]
    pub once: bool,
    /// Which of the page's prices, when the owner chose one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub price: Option<Pick>,
}

fn default_every() -> u32 {
    DEFAULT_EVERY
}

impl Watch {
    pub fn check(&self) -> Result<()> {
        let url = url::Url::parse(&self.url).map_err(|_| anyhow::anyhow!("That is not a web address. Paste the page's full link, starting with https://."))?;
        if !matches!(url.scheme(), "http" | "https") || url.host_str().is_none() {
            bail!("Heron can only watch http and https pages.");
        }
        if !EVERY.contains(&self.every) {
            bail!("A page can be checked every {} minutes at most, and once a week at least.", EVERY.start());
        }
        match &self.when {
            When::Says { text } | When::StopsSaying { text } | When::Changes { about: Some(text) } => {
                if !text.chars().any(char::is_alphanumeric) {
                    bail!("Say which words to look for on the page.");
                }
                if text.chars().count() > MAX_TEXT {
                    bail!("The words to look for can be at most {MAX_TEXT} characters.");
                }
            }
            When::PriceAtMost { amount, .. } if !amount.is_finite() || *amount <= 0.0 => bail!("Give a price above zero."),
            _ => {}
        }
        Ok(())
    }

    /// The trigger to store for this watch.
    pub fn trigger(&self) -> Result<String> {
        self.check()?;
        Ok(format!("{PREFIX}{}", serde_json::to_string(self)?))
    }

    /// The watch in a schedule's `cron`, if it is one.
    pub fn of(trigger: &str) -> Option<Watch> {
        serde_json::from_str(trigger.strip_prefix(PREFIX)?).ok()
    }

    pub fn host(&self) -> String {
        let host = crate::egress::host_from_target(&self.url);
        host.strip_prefix("www.").map(str::to_string).unwrap_or(host)
    }

    /// "When the price at shop.example is $50.00 or less"
    pub fn describe(&self) -> String {
        let host = self.host();
        match &self.when {
            When::Changes { about: None } => format!("When the page at {host} changes"),
            When::Changes { about: Some(about) } => format!("When a line about \"{about}\" changes on the page at {host}"),
            When::Says { text } => format!("When the page at {host} says \"{text}\""),
            When::StopsSaying { text } => format!("When the page at {host} no longer says \"{text}\""),
            When::PriceAtMost { amount, currency, below } => {
                let money = Price { amount: *amount, currency: currency.clone() }.show();
                if *below { format!("When the price at {host} is below {money}") } else { format!("When the price at {host} is {money} or less") }
            }
            When::PriceDrops => format!("When the price at {host} drops"),
            When::PriceChanges => format!("When the price at {host} changes"),
        }
    }

    pub fn how_often(&self) -> String {
        match self.every {
            60 => "every hour".into(),
            1440 => "every day".into(),
            10080 => "every week".into(),
            m if m % 1440 == 0 => format!("every {} days", m / 1440),
            m if m % 60 == 0 => format!("every {} hours", m / 60),
            m => format!("every {m} minutes"),
        }
    }
}

fn re(cell: &'static OnceLock<Regex>, pattern: &str) -> &'static Regex {
    cell.get_or_init(|| Regex::new(pattern).expect("a fixed pattern"))
}

/// Whether a phrase names a web page, so it can only be a page watch.
pub fn names_a_page(phrase: &str) -> bool {
    static URL: OnceLock<Regex> = OnceLock::new();
    re(&URL, r"(?i)https?://\S").is_match(phrase)
}

/// The watch in "when https://… changes", "when the price at https://… drops below $50" or
/// "when https://… says "in stock", every 30 minutes". None when the phrase is not one of those.
pub fn parse_phrase(phrase: &str) -> Option<Watch> {
    static URL: OnceLock<Regex> = OnceLock::new();
    static OFTEN: OnceLock<Regex> = OnceLock::new();
    static STOPS: OnceLock<Regex> = OnceLock::new();
    static SAYS: OnceLock<Regex> = OnceLock::new();
    static PRICE: OnceLock<Regex> = OnceLock::new();
    static LIMIT: OnceLock<Regex> = OnceLock::new();
    static DROPS: OnceLock<Regex> = OnceLock::new();
    static CHANGES: OnceLock<Regex> = OnceLock::new();
    static STARTS: OnceLock<Regex> = OnceLock::new();

    let phrase = phrase.trim();
    if !re(&STARTS, r"(?i)^when(ever)?\s").is_match(phrase) {
        return None;
    }
    let found = re(&URL, r#"(?i)https?://[^\s"'<>]+"#).find(phrase)?;
    let url = found.as_str().trim_end_matches(['.', ',', ';', ':', '!', '?', ')']).to_string();
    let mut rest = format!("{} {}", &phrase[..found.start()], &phrase[found.end()..]);

    let mut every = DEFAULT_EVERY;
    let often = re(&OFTEN, r"(?i),?\s*(?:checked |checking |check )?every\s+(\d{1,4}\s*)?(minute|min|hour|day|week)s?\s*\.?\s*$");
    if let Some(c) = often.captures(&rest) {
        let n: u32 = c.get(1).and_then(|n| n.as_str().trim().parse().ok()).unwrap_or(1);
        let unit = match c[2].to_lowercase().as_str() {
            "hour" => 60,
            "day" => 1440,
            "week" => 10080,
            _ => 1,
        };
        every = n.saturating_mul(unit);
        let end = c.get(0).map(|m| m.start()).unwrap_or(rest.len());
        rest.truncate(end);
    }

    let words = |rest: &str| -> Option<String> {
        let text = rest.trim().trim_end_matches('.').trim().trim_matches(['"', '\'', '“', '”', '‘', '’']).trim();
        (!text.is_empty()).then(|| text.to_string())
    };
    let when = if let Some(m) = re(&STOPS, r"(?i)\b(?:no longer|stops?|does not|doesn['’]t)\s+(?:says?|saying|shows?|showing|mentions?|mentioning|contains?|containing)\b").find(&rest) {
        When::StopsSaying { text: words(&rest[m.end()..])? }
    } else if let Some(m) = re(&SAYS, r"(?i)\b(?:says|shows|mentions|contains)\b").find(&rest) {
        When::Says { text: words(&rest[m.end()..])? }
    } else if re(&PRICE, r"(?i)\b(?:price|cost|costs)\b").is_match(&rest) {
        if let Some(c) = re(&LIMIT, r"(?i)\b(below|under|less than|cheaper than|at most|down to|to|is)\s+(.*\d.*)$").captures(&rest) {
            let limit = price::typed(&c[2])?;
            When::PriceAtMost { amount: limit.amount, currency: limit.currency, below: matches!(c[1].to_lowercase().as_str(), "below" | "under" | "less than" | "cheaper than") }
        } else if re(&DROPS, r"(?i)\b(?:drops?|falls?|goes down|decreases?|is reduced|gets cheaper)\b").is_match(&rest) {
            When::PriceDrops
        } else if re(&CHANGES, r"(?i)\b(?:changes?|is changed|updates?|is updated)\b").is_match(&rest) {
            When::PriceChanges
        } else {
            return None;
        }
    } else if re(&CHANGES, r"(?i)\b(?:changes?|is changed|updates?|is updated)\b").is_match(&rest) {
        When::Changes { about: None }
    } else {
        return None;
    };
    let once = when.once_by_default();
    let watch = Watch { url, when, every, once, price: None };
    watch.check().ok()?;
    Some(watch)
}

/// Whether a trigger's page may be watched: a public web address. Other triggers pass.
pub async fn check_address(trigger: &str) -> Result<()> {
    if let Some(watch) = Watch::of(trigger) {
        crate::permissions::check_url(&watch.url).await?;
    }
    Ok(())
}

/// Whether one more watch may be on.
pub fn room(store: &crate::store::Store) -> Result<()> {
    let on = store.triggers()?.iter().filter(|s| s.cron.starts_with(PREFIX)).count();
    if on >= MAX_WATCHES {
        bail!("Heron already watches {on} pages, which is the most it does at once. Remove one first.");
    }
    Ok(())
}

/// The checks every way of adding a trigger that is on goes through.
pub async fn may_add(store: &crate::store::Store, trigger: &str) -> Result<()> {
    if trigger.starts_with(PREFIX) {
        check_address(trigger).await?;
        room(store)?;
    }
    Ok(())
}

/// What one look at a page found.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Page {
    pub title: String,
    /// The visible text, one entry per line, without the parts that change by themselves.
    pub lines: Vec<String>,
    /// The page is longer than what is compared.
    pub cut: bool,
    pub prices: Vec<price::Found>,
}

/// Read a downloaded page. Slow on a large page, and the page's author chose every byte of it, so
/// callers run it off the async threads and wait only so long.
pub fn read(ctype: &str, body: &[u8]) -> Result<Page> {
    let html = ctype.contains("html") || (ctype.is_empty() && body.trim_ascii_start().starts_with(b"<"));
    let source = String::from_utf8_lossy(body);
    let text = if html {
        // One line per block and no wrapping, so an edit moves no other line.
        let layout = html2text::config::plain_no_decorate().raw_mode(true).link_footnotes(false);
        let read = crate::tools::web::page_tree(source.as_bytes());
        // How much is missing depends on how busy the computer was. That is not a change of the page.
        if !read.whole {
            bail!("the page takes too long to read");
        }
        layout.dom_to_render_tree(&read.tree).and_then(|tree| layout.render_to_string(tree, 100_000)).map_err(|e| anyhow::anyhow!("the page could not be read ({e})"))?
    } else if ctype.is_empty() || ctype.starts_with("text/") || ctype.contains("json") || ctype.contains("xml") {
        source.to_string()
    } else {
        bail!("it is not a web page but a file ({})", crate::util::preview(ctype, 60));
    };
    let (text, _) = crate::hidden_text::strip(&text);
    let mut page = Page { title: if html { title_of(&source) } else { String::new() }, cut: body.len() >= crate::tools::web::MAX_BODY, ..Default::default() };
    let mut chars = 0;
    for line in text.lines() {
        // The marks the text form puts in front of headings, lists and quotes.
        let line = tidy(if html { line.trim_start().trim_start_matches(['#', '*', '>', ' ']) } else { line });
        if !line.chars().any(char::is_alphanumeric) {
            continue;
        }
        chars += line.len();
        if page.lines.len() >= MAX_LINES || chars > MAX_CHARS {
            page.cut = true;
            break;
        }
        page.lines.push(line);
    }
    page.prices = price::find(if html { &source } else { "" }, &page.lines);
    Ok(page)
}

/// One line with its spaces made even, and "5 minutes ago" and running clocks taken out: they differ
/// on every look and are never what someone waits for.
fn tidy(line: &str) -> String {
    static AGO: OnceLock<Regex> = OnceLock::new();
    static CLOCK: OnceLock<Regex> = OnceLock::new();
    let line = line.split_whitespace().collect::<Vec<_>>().join(" ");
    let line = re(&AGO, r"(?i)\b(?:\d+|an?|one)\s*(?:s|m|h|d|secs?|seconds?|mins?|minutes?|hrs?|hours?|days?)\s+ago\b").replace_all(&line, "").to_string();
    let line = re(&CLOCK, r"\b\d{1,2}:\d{2}:\d{2}\b").replace_all(&line, "").to_string();
    line.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn title_of(html: &str) -> String {
    static TITLE: OnceLock<Regex> = OnceLock::new();
    let raw = re(&TITLE, r"(?is)<title[^>]*>(.*?)</title>").captures(html).map(|c| price::unescape(&c[1])).unwrap_or_default();
    crate::util::preview(&raw.split_whitespace().collect::<Vec<_>>().join(" "), 120)
}

impl Page {
    fn letters(&self) -> usize {
        self.lines.iter().map(|l| l.chars().filter(|c| c.is_alphanumeric()).count()).sum()
    }

    /// Why this answer is not the page the owner meant, if it is not: a robot check, or a page that
    /// only a browser running its scripts can show.
    pub fn trouble(&self) -> Option<&'static str> {
        const WALLS: &[&str] = &["just a moment", "attention required", "robot check", "verify you are human", "verify you are a human", "verifying you are human", "are you a robot", "not a robot", "unusual traffic", "access denied", "enable javascript and cookies to continue", "pardon our interruption"];
        let letters = self.letters();
        if letters < 1_500 {
            let text = format!("{}\n{}", self.title, self.lines.join(" ")).to_lowercase();
            if WALLS.iter().any(|w| text.contains(w)) {
                return Some("the site asked whether Heron is a robot and did not show the page");
            }
        }
        (letters < MIN_TEXT && self.prices.is_empty()).then_some("the page shows almost no text without a full browser, which page watches do not use")
    }

    /// Whether the page's text has these words, whatever their case, spacing or line breaks.
    pub fn says(&self, words: &str) -> bool {
        let flat = |s: &str| s.to_lowercase().replace(['“', '”'], "\"").replace(['‘', '’'], "'").split_whitespace().collect::<Vec<_>>().join(" ");
        flat(&self.lines.join(" ")).contains(&flat(words))
    }
}

/// A page's words made safe to show in a notice: on one line, short, and with nothing a Markdown
/// reader would turn into a link, a picture or a heading.
pub fn quote(text: &str) -> String {
    let plain: String = text.chars().filter(|c| !c.is_control()).map(|c| if matches!(c, '[' | ']' | '<' | '>' | '`' | '*' | '_' | '#' | '|' | '\\' | '~') { ' ' } else { c }).collect();
    let plain = plain.replace("://", " ").split_whitespace().collect::<Vec<_>>().join(" ");
    crate::util::preview(&plain, 160)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn phrase(p: &str) -> When {
        parse_phrase(p).unwrap_or_else(|| panic!("{p}")).when
    }

    fn at_most(amount: f64, currency: &str, below: bool) -> When {
        When::PriceAtMost { amount, currency: currency.into(), below }
    }

    #[tokio::test]
    async fn every_new_watch_needs_a_public_address_and_room() {
        let store = crate::store::Store::in_memory().unwrap();
        let trigger = |phrase: &str| crate::schedule::parse_trigger(phrase).unwrap();
        let shop = trigger("when https://shop.example/ changes");
        assert!(may_add(&store, &trigger("when http://127.0.0.1/ changes")).await.is_err());
        for _ in 0..MAX_WATCHES {
            may_add(&store, &shop).await.unwrap();
            store.add_trigger("w", &shop, "", "").unwrap();
        }
        assert!(may_add(&store, &shop).await.unwrap_err().to_string().contains("Remove one first"));
        assert!(may_add(&store, &trigger("when notes/*.md changes")).await.is_ok(), "other triggers are not counted");
    }

    #[test]
    fn phrases_people_say_become_watches() {
        assert_eq!(phrase("when https://a.example/x changes"), When::Changes { about: None });
        assert_eq!(phrase("whenever the page at https://a.example is updated."), When::Changes { about: None });
        assert_eq!(phrase("when https://a.example says \"In stock\""), When::Says { text: "In stock".into() });
        assert_eq!(phrase("When https://a.example no longer says sold out"), When::StopsSaying { text: "sold out".into() });
        assert_eq!(phrase("when https://a.example stops showing “Sold out”."), When::StopsSaying { text: "Sold out".into() });
        assert_eq!(phrase("when the price at https://a.example/p?id=9 drops below $50"), at_most(50.0, "$", true));
        assert_eq!(phrase("when the price on https://a.example drops to €1.299,50"), at_most(1299.5, "EUR", false));
        assert_eq!(phrase("when https://a.example costs less than 80 GBP"), at_most(80.0, "GBP", true));
        assert_eq!(phrase("when the price at https://a.example drops"), When::PriceDrops);
        assert_eq!(phrase("when the price at https://a.example changes"), When::PriceChanges);
        let w = parse_phrase("when https://a.example/x, changes, every 30 minutes").unwrap();
        assert_eq!((w.url.as_str(), w.every, w.once), ("https://a.example/x", 30, false));
        let w = parse_phrase("when https://a.example says \"tickets\" every day").unwrap();
        assert_eq!((w.every, w.once), (1440, true));
        assert_eq!(w.when, When::Says { text: "tickets".into() });
        for no in ["when a.example changes", "https://a.example changes", "when https://a.example feels nice", "when https://a.example says \"\"", "when https://a.example changes every 1 minute", "daily 08:00"] {
            assert_eq!(parse_phrase(no), None, "{no}");
        }
    }

    #[test]
    fn a_watch_survives_being_stored() {
        let w = parse_phrase("when the price at https://www.shop.example/lamp drops below $50").unwrap();
        assert_eq!(Watch::of(&w.trigger().unwrap()), Some(w.clone()));
        assert_eq!(w.describe(), "When the price at shop.example is below $50.00");
        assert_eq!(Watch::of("@file:**"), None);
        assert_eq!(Watch::of("@page:nonsense"), None);
        let bad = |f: fn(&mut Watch)| {
            let mut w = w.clone();
            f(&mut w);
            assert!(w.trigger().is_err(), "{w:?}");
        };
        bad(|w| w.url = "file:///etc/passwd".into());
        bad(|w| w.url = "shop".into());
        bad(|w| w.every = 1);
        bad(|w| w.every = 100_000);
        bad(|w| w.when = When::Says { text: " .. ".into() });
        bad(|w| w.when = When::PriceAtMost { amount: 0.0, currency: String::new(), below: false });
        bad(|w| w.when = When::PriceAtMost { amount: f64::NAN, currency: String::new(), below: false });
    }

    #[test]
    fn a_page_becomes_even_lines() {
        let html = "<html><head><title>Lamp &amp; more</title><style>p{color:red}</style></head><body><h1>Lamp</h1><p>In   <b>stock</b>\n now</p><hr><p>Updated 5 minutes ago</p><script>evil()</script><table><tr><td>Size</td><td>Large</td></tr></table></body></html>";
        let page = read("text/html", html.as_bytes()).unwrap();
        assert_eq!(page.title, "Lamp & more");
        assert_eq!(page.lines, ["Lamp", "In stock now", "Updated", "Size", "Large"]);
        assert!(page.says("in STOCK") && page.says("lamp in stock") && !page.says("sold out"));
        assert!(read("image/png", b"x").is_err());
        assert_eq!(read("text/plain", b"one\ntwo").unwrap().lines, ["one", "two"]);
    }

    #[test]
    fn robot_checks_and_empty_shells_are_not_the_page() {
        let page = |html: &str| read("text/html", html.as_bytes()).unwrap();
        assert!(page("<title>Just a moment...</title><p>Checking your browser before you continue to the shop</p>").trouble().unwrap().contains("robot"));
        assert!(page("<div id=root></div><script src=app.js></script>").trouble().unwrap().contains("browser"));
        assert_eq!(page("<p>The council meets on the first Monday of every month.</p>").trouble(), None);
    }

    #[test]
    fn quoted_page_text_cannot_carry_a_link() {
        let q = quote("Buy [now](https://evil.example) ![x](https://evil.example/p.png)\n# <b>Big</b>");
        assert!(!q.contains("](") && !q.contains("://") && !q.contains('#') && !q.contains('<') && !q.contains('\n'), "{q}");
    }
}

//! Web tools: fetch a page as readable text, and keyless web search.
//! All web content is returned wrapped as untrusted data.

use super::{arg_str, opt_i64, schema, FnTool, ToolCtx};
use crate::permissions::{check_url, local_web_fetch_allowed, trusted_web_proxy_enabled, url_host_obviously_local, web_goes_through_proxy, PublicOnlyResolver, Effect};
use anyhow::{anyhow, bail, Result};
use futures_util::StreamExt;
use regex::Regex;
use serde_json::{json, Value};
use std::sync::OnceLock;
use std::time::{Duration, Instant};

pub(crate) const MAX_BODY: usize = 3 * 1024 * 1024;

/// Never allow a redirect to escape the original URL's security policy.
/// Unlike the initial URL, redirect targets are not passed to check_url:
/// they must be validated synchronously by reqwest's redirect callback.
fn redirect_target_allowed(previous: Option<&url::Url>, target: &url::Url, allow_local: bool) -> bool {
    if !matches!(target.scheme(), "http" | "https") {
        return false;
    }
    if !target.username().is_empty() || target.password().is_some() {
        return false;
    }
    // Prevent requests initiated over TLS from leaking URL parameters
    // over a downgraded, plaintext redirect.
    if previous.is_some_and(|url| url.scheme() == "https") && target.scheme() == "http" {
        return false;
    }
    allow_local || !url_host_obviously_local(target)
}

// A proxy is never a silent opt-out from connect-time address screening.
// This small decision is tested without mutating the process environment.
fn use_system_proxy(explicitly_trusted: bool, configured: bool) -> bool {
    explicitly_trusted && configured
}

fn client() -> &'static reqwest::Client {
    static C: OnceLock<reqwest::Client> = OnceLock::new();
    C.get_or_init(|| {
        let allow_local = local_web_fetch_allowed();
        // reqwest automatically reads HTTP(S)_PROXY/ALL_PROXY. If any are
        // present, it skips the direct origin DNS resolution that our SSRF
        // guard normally validates. Fail closed to direct connections by
        // default. A deliberately trusted system proxy is opt-in.
        let trusted_proxy = use_system_proxy(trusted_web_proxy_enabled(), web_goes_through_proxy());
        let mut builder = reqwest::Client::builder();
        if !trusted_proxy {
            builder = builder.no_proxy();
        }
        if !allow_local && !trusted_proxy {
            // Refuse private addresses at the connection point, for
            // initial requests and all redirects, including DNS rebinding.
            builder = builder.dns_resolver(std::sync::Arc::new(PublicOnlyResolver));
        }
        builder
            .timeout(Duration::from_secs(30))
            .connect_timeout(Duration::from_secs(10))
            .user_agent("Mozilla/5.0 (compatible; HeronAgent/0.1)")
            // A public page must not be able to redirect the agent into the local network.
            .redirect(reqwest::redirect::Policy::custom(move |attempt| {
                if attempt.previous().len() >= 5 {
                    attempt.error("too many redirects")
                } else if !redirect_target_allowed(attempt.previous().last(), attempt.url(), allow_local) {
                    attempt.error("unsafe redirect target (local address, credentials, scheme, or HTTPS downgrade)")
                } else {
                    attempt.follow()
                }
            }))
            .build()
            .expect("http client")
    })
}

/// A site that answered with something other than the page.
#[derive(Debug)]
pub(crate) struct HttpStatus {
    pub status: reqwest::StatusCode,
    /// Seconds the site asked to be left alone for, or 0.
    pub retry_after: i64,
}

impl std::fmt::Display for HttpStatus {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "HTTP {}", self.status)
    }
}

impl std::error::Error for HttpStatus {}

pub(crate) async fn get_limited(url: url::Url) -> Result<(String, Vec<u8>)> {
    get_landed(url).await.map(|(_, ctype, body)| (ctype, body))
}

/// [`get_limited`], with the address the request ended at.
pub(crate) async fn get_landed(url: url::Url) -> Result<(url::Url, String, Vec<u8>)> {
    let resp = open(url).await?;
    let landed = resp.url().clone();
    let ctype = resp.headers().get("content-type").and_then(|v| v.to_str().ok()).unwrap_or("").to_lowercase();
    let (body, _) = read_up_to(resp, MAX_BODY).await?;
    Ok((landed, ctype, body))
}

/// Ask for `url`. Anything but a page is an [`HttpStatus`] error.
pub(crate) async fn open(url: url::Url) -> Result<reqwest::Response> {
    let resp = client().get(url).send().await.map_err(|e| anyhow!("request failed: {e}"))?;
    let status = resp.status();
    if !status.is_success() {
        let retry_after = resp.headers().get("retry-after").and_then(|v| v.to_str().ok()).and_then(|v| v.trim().parse().ok()).unwrap_or(0);
        return Err(HttpStatus { status, retry_after }.into());
    }
    Ok(resp)
}

/// The first `most` bytes of an answer, and whether that is all of it.
pub(crate) async fn read_up_to(resp: reqwest::Response, most: usize) -> Result<(Vec<u8>, bool)> {
    let mut body = Vec::new();
    let mut stream = resp.bytes_stream();
    while let Some(chunk) = stream.next().await {
        body.extend_from_slice(&chunk?);
        if body.len() > most {
            body.truncate(most);
            return Ok((body, false));
        }
    }
    Ok((body, true))
}

/// The deepest nesting a page keeps. Laying a page out calls itself for each level, so the page must not
/// decide how much stack that takes.
const DEEPEST: usize = 200;
/// How long reading in the tags of one page may take. What came before that is kept.
const PARSE_FOR: Duration = Duration::from_secs(4);
/// How long the caller of [`page_text`] waits.
const TEXT_WAIT: Duration = Duration::from_secs(10);

/// The words of a web page. No page makes it run out of stack, but one made to be slow can take seconds:
/// async code that reads whole pages calls [`page_text`].
pub fn html_to_text(html: &[u8]) -> String {
    let layout = html2text::config::plain();
    let page = page_tree(html);
    let mut text = layout.dom_to_render_tree(&page.tree).and_then(|tree| layout.render_to_string(tree, 100)).unwrap_or_else(|_| String::from_utf8_lossy(html).to_string());
    if !page.whole {
        text.push_str("\n[The rest of this page took too long to read and is left out.]\n");
    }
    text
}

/// [`html_to_text`] away from the threads that serve everything else, and with an end.
pub async fn page_text(html: Vec<u8>) -> Result<String> {
    let work = tokio::task::spawn_blocking(move || html_to_text(&html));
    match tokio::time::timeout(TEXT_WAIT, work).await {
        Ok(text) => text.map_err(|_| anyhow!("the page could not be turned into text")),
        Err(_) => bail!("the page takes too long to turn into text"),
    }
}

/// A web page read in, for laying out with html2text.
pub struct Page {
    pub tree: html2text::RcDom,
    /// False when reading took too long and the end is missing. How much is missing depends on how busy
    /// the computer was, so two such pages must not be compared.
    pub whole: bool,
}

/// Reads a web page in. Every use of html2text goes through this: what is
/// nested deeper than [`DEEPEST`] keeps its words, one line for each element, and loses its layout.
pub fn page_tree(html: &[u8]) -> Page {
    let (tree, whole) = parse(html, PARSE_FOR);
    let mut line_break = None;
    let mut todo = vec![(tree.document.clone(), 0)];
    while let Some((node, depth)) = todo.pop() {
        if depth < DEEPEST {
            todo.extend(node.children.borrow().iter().map(|child| (child.clone(), depth + 1)));
            continue;
        }
        let mut below: Vec<_> = std::mem::take(&mut *node.children.borrow_mut()).into_iter().rev().collect();
        let mut kept = Vec::new();
        while let Some(child) = below.pop() {
            let html2text::Element { name, .. } = &child.data else {
                kept.push(child);
                continue;
            };
            if !["script", "style", "template"].contains(&&*name.local) {
                let line_break = line_break.get_or_insert_with(a_line_break);
                let inside = std::mem::take(&mut *child.children.borrow_mut());
                if !inside.is_empty() {
                    below.extend(line_break.clone());
                }
                below.extend(inside.into_iter().rev());
                kept.extend(line_break.clone());
            }
        }
        *node.children.borrow_mut() = kept;
    }
    Page { tree, whole }
}

/// The page, and whether all of it was read within `time`.
fn parse(html: &[u8], time: Duration) -> (html2text::RcDom, bool) {
    use html5ever::tendril::TendrilSink;
    let since = Instant::now();
    let mut parser = html5ever::parse_document(html2text::RcDom::default(), Default::default()).from_utf8();
    let mut parts = html.chunks(4096);
    for part in parts.by_ref() {
        parser.process(part.into());
        if since.elapsed() > time {
            break;
        }
    }
    (parser.finish(), parts.next().is_none())
}

fn a_line_break() -> Option<html2text::Handle> {
    // Kept until the end: a node that is dropped empties everything below it.
    let (tree, _) = parse(b"<br>", PARSE_FOR);
    let mut todo = vec![tree.document.clone()];
    while let Some(node) = todo.pop() {
        if matches!(&node.data, html2text::Element { name, .. } if &*name.local == "br") {
            return Some(node);
        }
        todo.extend(node.children.borrow().iter().cloned());
    }
    None
}

async fn fetch_for_tool(permit: &crate::capability_gate::Permit, url: url::Url) -> Result<(String, Vec<u8>)> {
    permit.ensure(crate::capability_gate::ActionKind::WebFetch)?;
    get_limited(url).await
}

async fn web_fetch(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let raw = arg_str(args, "url")?;
    let _permit = crate::capability_gate::take(crate::capability_gate::ActionKind::WebFetch, &crate::capability_gate::target_of("web_fetch", args), ctx)?;
    let url = match check_url(raw).await {
        Ok(url) => url,
        Err(err) => {
            note_web(ctx, raw, 0, false);
            return Err(err);
        }
    };
    let max_chars = opt_i64(args, "max_chars").unwrap_or(20_000).clamp(500, 100_000) as usize;
    let (ctype, body) = match fetch_for_tool(&_permit, url).await {
        Ok(body) => body,
        Err(err) => {
            note_web(ctx, raw, 0, true);
            return Err(err);
        }
    };
    note_web(ctx, raw, body.len() as i64, true);
    let text = if ctype.contains("html") || (ctype.is_empty() && body.starts_with(b"<")) {
        page_text(body).await?
    } else if ctype.starts_with("text/") || ctype.contains("json") || ctype.contains("xml") || ctype.contains("javascript") || ctype.is_empty() {
        String::from_utf8_lossy(&body).to_string()
    } else {
        bail!("unsupported content type '{ctype}' ({} bytes) — only text content can be read", body.len());
    };
    Ok(crate::util::truncate_middle(text.trim(), max_chars))
}

#[derive(Debug, PartialEq)]
pub struct SearchResult {
    pub title: String,
    pub url: String,
    pub snippet: String,
}

fn strip_tags(s: &str) -> String {
    static T: OnceLock<Regex> = OnceLock::new();
    let no_tags = T.get_or_init(|| Regex::new(r"<[^>]+>").unwrap()).replace_all(s, "");
    no_tags.replace("&amp;", "&").replace("&quot;", "\"").replace("&#x27;", "'").replace("&#39;", "'").replace("&lt;", "<").replace("&gt;", ">").replace("&nbsp;", " ").trim().to_string()
}

/// Parse DuckDuckGo's HTML results page.
pub fn parse_ddg(html: &str) -> Vec<SearchResult> {
    static A: OnceLock<Regex> = OnceLock::new();
    static S: OnceLock<Regex> = OnceLock::new();
    let a = A.get_or_init(|| Regex::new(r#"(?s)<a[^>]*class="result__a"[^>]*href="([^"]+)"[^>]*>(.*?)</a>"#).unwrap());
    let s = S.get_or_init(|| Regex::new(r#"(?s)class="result__snippet"[^>]*>(.*?)</(?:a|td|div)>"#).unwrap());
    let links: Vec<_> = a.captures_iter(html).collect();
    links
        .iter()
        .enumerate()
        .filter_map(|(i, c)| {
            // A result's own snippet is before the next result's link. Not every result has one.
            let until = links.get(i + 1).map_or(html.len(), |next| next.get(0).unwrap().start());
            let own = &html[c.get(0).unwrap().end()..until];
            let mut href = c[1].replace("&amp;", "&");
            if href.starts_with("//") {
                href = format!("https:{href}");
            }
            // DDG wraps targets as /l/?uddg=<encoded url>
            if let Ok(u) = url::Url::parse(&href) {
                if let Some((_, target)) = u.query_pairs().find(|(k, _)| k == "uddg") {
                    href = target.to_string();
                }
            }
            if href.contains("duckduckgo.com/y.js") {
                return None; // ad
            }
            Some(SearchResult { title: strip_tags(&c[2]), url: href, snippet: s.captures(own).map(|s| strip_tags(&s[1])).unwrap_or_default() })
        })
        .collect()
}

fn note_web(ctx: &ToolCtx, url: &str, bytes: i64, allowed: bool) {
    let (surface, agent) = crate::egress::context(&ctx.store, &ctx.session_id);
    let host = crate::egress::host_from_target(url);
    let approval = crate::egress::current_approval_id();
    crate::egress::record(&ctx.store, crate::egress::Note { host: &host, surface: &surface, agent: &agent, session_id: &ctx.session_id, bytes, allowed, approval_id: &approval });
}

/// Keyless public search. Evolution research uses this seam and still treats every hit as outside content.
pub async fn search_public(query: &str, limit: usize) -> Result<Vec<SearchResult>> {
    Ok(search(query, limit).await?.0)
}

async fn search(query: &str, limit: usize) -> Result<(Vec<SearchResult>, i64)> {
    let limit = limit.clamp(1, 20);
    let url = url::Url::parse_with_params("https://html.duckduckgo.com/html/", &[("q", query)])?;
    let (_, body) = get_limited(url).await?;
    Ok(results_in(&body, limit))
}

/// The first `limit` results on a results page, and the size of that page in bytes.
fn results_in(body: &[u8], limit: usize) -> (Vec<SearchResult>, i64) {
    (parse_ddg(&String::from_utf8_lossy(body)).into_iter().take(limit).collect(), body.len() as i64)
}

async fn web_search(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let query = arg_str(args, "query")?;
    let permit = crate::capability_gate::take(crate::capability_gate::ActionKind::WebFetch, &crate::capability_gate::target_of("web_search", args), ctx)?;
    permit.ensure(crate::capability_gate::ActionKind::WebFetch)?;
    let limit = opt_i64(args, "limit").unwrap_or(8).clamp(1, 20) as usize;
    let (results, size) = search(query, limit).await.map_err(|err| {
        note_web(ctx, "https://html.duckduckgo.com/html/", 0, true);
        anyhow!("search failed: {err}")
    })?;
    note_web(ctx, "https://html.duckduckgo.com/html/", size, true);
    if results.is_empty() {
        return Ok("no results (the search provider returned nothing parseable; try rephrasing or fetch a known URL directly)".into());
    }
    Ok(results.iter().take(limit).enumerate().map(|(i, r)| format!("{}. {}\n   {}\n   {}", i + 1, r.title, r.url, r.snippet)).collect::<Vec<_>>().join("\n"))
}

/// What the model is told the reader can open. It must match the setting: told that local addresses
/// are refused while they are allowed, a model reaches for `curl` in the shell and never tries.
fn fetch_description(local_allowed: bool) -> &'static str {
    if local_allowed {
        "Fetch a web page or text resource and return it as readable text. Addresses on this computer and the local network can be opened too."
    } else {
        "Fetch a public web page or text resource and return it as readable text. Cannot access local/internal addresses."
    }
}

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: "web_fetch",
            description: fetch_description(local_web_fetch_allowed()),
            parameters: schema(json!({"url": {"type": "string"}, "max_chars": {"type": "integer", "description": "Default 20000"}}), &["url"]),
            summary: |a| a.get("url").and_then(|u| u.as_str()).unwrap_or("").to_string(),
            // An address the user gave is read. Any other was composed by the model, and whatever it
            // put in the address is sent to that site.
            risk: |a, c| if a.get("url").and_then(|u| u.as_str()).map(|u| c.seen_urls.contains(u)).unwrap_or(false) { Effect::NetworkRead } else { Effect::NetworkEgress },
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(web_fetch(a, c)),
        },
        FnTool {
            name: "web_search",
            description: "Search the web. Returns titles, URLs and snippets. Follow up with web_fetch to read a result.",
            parameters: schema(json!({"query": {"type": "string"}, "limit": {"type": "integer", "description": "Default 8"}}), &["query"]),
            summary: |a| a.get("query").and_then(|u| u.as_str()).unwrap_or("").to_string(),
            // The query is text the model wrote and it leaves the computer.
            risk: |_, _| Effect::NetworkEgress,
            detail: None,
            untrusted: true,
            target: None,
            run: |a, c| Box::pin(web_search(a, c)),
        },
    ]
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inherited_proxy_never_disables_ssrf_guard_without_opt_in() {
        assert!(!use_system_proxy(false, false));
        assert!(!use_system_proxy(false, true));
        assert!(!use_system_proxy(true, false));
        assert!(use_system_proxy(true, true));
    }

    #[test]
    fn redirect_cannot_escape_origin_safety_policy() {
        let https = url::Url::parse("https://example.org/page").unwrap();
        let http = url::Url::parse("http://example.org/page").unwrap();
        let internal = url::Url::parse("http://localhost./admin").unwrap();
        let private = url::Url::parse("http://169.254.169.254/latest").unwrap();
        let credentialed = url::Url::parse("https://name:secret@example.org/").unwrap();
        let ftp = url::Url::parse("ftp://example.org/file").unwrap();
        let other_public = url::Url::parse("https://www.rust-lang.org/").unwrap();

        assert!(redirect_target_allowed(Some(&https), &other_public, false));
        assert!(!redirect_target_allowed(Some(&https), &internal, false));
        assert!(!redirect_target_allowed(Some(&http), &private, false));
        assert!(!redirect_target_allowed(Some(&https), &http, false));
        assert!(!redirect_target_allowed(Some(&https), &credentialed, false));
        assert!(!redirect_target_allowed(Some(&https), &ftp, false));
        assert!(redirect_target_allowed(Some(&http), &internal, true));
    }

    #[test]
    fn parses_ddg_results() {
        let html = r#"
        <div class="result"><h2 class="result__title"><a rel="nofollow" class="result__a" href="//duckduckgo.com/l/?uddg=https%3A%2F%2Fwww.rust%2Dlang.org%2F&amp;rut=abc">Rust <b>Programming</b> Language</a></h2>
        <a class="result__snippet" href="x">A language empowering <b>everyone</b> &amp; more.</a></div>
        <div class="result"><a class="result__a" href="https://example.com/page">Example</a>
        <a class="result__snippet" href="x">Second snippet</a></div>"#;
        let r = parse_ddg(html);
        assert_eq!(r.len(), 2);
        assert_eq!(r[0], SearchResult { title: "Rust Programming Language".into(), url: "https://www.rust-lang.org/".into(), snippet: "A language empowering everyone & more.".into() });
        assert_eq!(r[1].url, "https://example.com/page");
    }

    #[test]
    fn a_result_without_a_snippet_does_not_take_the_next_ones() {
        let html = r#"<div class="result"><a class="result__a" href="https://one.example/">One</a></div>
        <div class="result"><a class="result__a" href="https://duckduckgo.com/y.js?ad=1">Ad</a><a class="result__snippet" href="x">Buy now</a></div>
        <div class="result"><a class="result__a" href="https://two.example/">Two</a><a class="result__snippet" href="x">About two</a></div>"#;
        let got: Vec<_> = parse_ddg(html).into_iter().map(|r| (r.title, r.snippet)).collect();
        assert_eq!(got, [("One".to_string(), String::new()), ("Two".into(), "About two".into())]);
    }

    #[test]
    fn a_search_is_noted_with_the_size_of_the_page_whatever_the_limit() {
        let html = br#"<a class="result__a" href="https://one.example/">One</a><a class="result__a" href="https://two.example/">Two</a>"#;
        for limit in [1, 2] {
            let (results, size) = results_in(html, limit);
            assert_eq!((results.len(), size), (limit, html.len() as i64));
        }
    }

    #[test]
    fn html_becomes_readable_text() {
        let t = html_to_text(b"<html><body><h1>Title</h1><p>Hello <b>world</b></p><script>evil()</script></body></html>");
        assert!(t.contains("Title") && t.contains("Hello"));
        assert!(!t.contains("evil"));
        assert_eq!(t, html2text::from_read(&b"<html><body><h1>Title</h1><p>Hello <b>world</b></p><script>evil()</script></body></html>"[..], 100).unwrap());
    }

    /// Runs where the stack is as small as on Heron's own threads. Running out of it would end the test program.
    #[test]
    fn a_page_says_when_its_end_is_missing() {
        let page = format!("<p>first</p>{}", "<p>word</p>".repeat(2000));
        assert!(page_tree(page.as_bytes()).whole);
        assert!(!html_to_text(page.as_bytes()).contains("left out"));
        assert!(!parse(page.as_bytes(), Duration::ZERO).1);
        assert!(parse(b"<p>short</p>", Duration::ZERO).1, "nothing was left to read");
    }

    #[tokio::test]
    async fn deeply_nested_pages_become_text_soon_and_safely() {
        let deep = |open: &str, close: &str| format!("<h1>Top</h1>{}bottom{}<p>After</p>", format!("{open}word ").repeat(50_000), close.repeat(50_000));
        let pages = [
            deep("<ul><li>", "</li></ul>"),
            deep("<blockquote>", "</blockquote>"),
            deep("<div>", "</div>"),
            deep("<table><tr><td>", "</td></tr></table>"),
            deep("<ul><li>", ""),
            deep("<span><div></span>", ""),
            deep("<b><p>", ""),
            deep("<svg><td><input>", ""),
        ];
        // At the same time, as each one may take seconds in a debug build.
        let since = Instant::now();
        let texts = futures_util::future::join_all(pages.into_iter().map(|p| page_text(p.into_bytes()))).await;
        for (i, text) in texts.into_iter().enumerate() {
            let text = text.unwrap_or_else(|e| panic!("page {i}: {e}"));
            assert!(text.contains("Top") && text.contains("word"), "page {i}: {}", &text[..text.len().min(200)]);
        }
        assert!(since.elapsed() < Duration::from_secs(30));
    }

    #[test]
    fn what_is_nested_too_deep_keeps_its_words_and_not_its_scripts() {
        let page = format!("<h1>Top</h1>{}<div>one</div><div>two<script>evil()</script></div>three{}<p>After</p>", "<div>".repeat(300), "</div>".repeat(300));
        assert_eq!(html_to_text(page.as_bytes()).split_whitespace().collect::<Vec<_>>(), ["#", "Top", "one", "two", "three", "After"]);
        // One level less than too deep is laid out as before.
        let page = format!("{}<ul><li>one</li><li>two</li></ul>{}", "<div>".repeat(150), "</div>".repeat(150));
        assert_eq!(html_to_text(page.as_bytes()), html2text::from_read(page.as_bytes(), 100).unwrap());
    }

    #[test]
    fn the_reader_says_it_opens_local_addresses_only_when_it_may() {
        assert!(fetch_description(false).contains("Cannot access local"));
        assert!(!fetch_description(true).contains("Cannot"), "{}", fetch_description(true));
        assert!(fetch_description(true).contains("this computer"));
    }
}

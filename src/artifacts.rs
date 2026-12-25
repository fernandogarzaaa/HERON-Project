//! Artifacts: documents, trackers and pages that bots make and the owner keeps, opens, pins and
//! changes (docs/features/artifacts.md). This file holds what each kind may contain, how a page is
//! made safe to show, exports, and the tools bots use. Keeping them is `store/artifacts.rs`.
//!
//! Everything in an artifact was written by a model, so none of it is trusted. A page never runs code
//! and never loads anything: [`page_document`] rebuilds it from a list of allowed tags and puts the
//! policy in front of it, and the Mac app shows it with scripts, network and navigation off as well.

use crate::permissions::Effect;
use crate::store::artifacts::{Artifact, Draft};
use crate::store::Store;
use crate::tools::office::{self, markdown};
use crate::tools::{arg_str, opt_bool, opt_i64, opt_str, schema, FnTool, ToolCtx};
use anyhow::{bail, Result};
use serde_json::{json, Value};
use std::sync::atomic::Ordering;

pub const MAX_CONTENT_BYTES: usize = 512 * 1024;
const MAX_TITLE_CHARS: usize = 120;
const MAX_COLUMNS: usize = 20;
const MAX_ROWS: usize = 1_000;
const MAX_CELL_CHARS: usize = 2_000;
const PREVIEW_CHARS: usize = 400;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Document,
    Tracker,
    Page,
}

impl Kind {
    pub fn parse(name: &str) -> Result<Kind> {
        Ok(match name {
            "document" => Kind::Document,
            "tracker" => Kind::Tracker,
            "page" => Kind::Page,
            _ => bail!("kind must be document, tracker or page"),
        })
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Kind::Document => "document",
            Kind::Tracker => "tracker",
            Kind::Page => "page",
        }
    }
}

// ---------- trackers ----------

/// A table the owner can edit. Every cell is text; a check column holds `true` or `false`.
#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Tracker {
    pub columns: Vec<Column>,
    pub rows: Vec<Vec<String>>,
}

#[derive(Debug, Clone, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
pub struct Column {
    pub name: String,
    /// `text`, `number`, `date`, `check` or `choice`.
    #[serde(rename = "type")]
    pub kind: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub options: Vec<String>,
}

fn cell_text(cell: &Value, check: bool) -> Result<String> {
    let text = match cell {
        Value::Null => String::new(),
        Value::String(s) => s.trim().to_string(),
        Value::Number(n) => n.to_string(),
        Value::Bool(b) => b.to_string(),
        _ => bail!("a cell must be text, a number, true, false or null"),
    };
    if check {
        return Ok(matches!(text.to_lowercase().as_str(), "true" | "yes" | "x" | "done" | "1").to_string());
    }
    if text.chars().count() > MAX_CELL_CHARS {
        bail!("a cell is over {MAX_CELL_CHARS} characters");
    }
    Ok(text)
}

impl Tracker {
    /// Read a tracker as a model writes it: columns as names or objects, cells of any simple type.
    pub fn parse(text: &str) -> Result<Tracker> {
        let v: Value = serde_json::from_str(text).map_err(|e| anyhow::anyhow!("a tracker's content must be JSON with columns and rows: {e}"))?;
        let Some(raw_columns) = v.get("columns").and_then(Value::as_array) else { bail!("a tracker needs a columns list") };
        if raw_columns.is_empty() || raw_columns.len() > MAX_COLUMNS {
            bail!("a tracker has 1 to {MAX_COLUMNS} columns");
        }
        let mut columns = vec![];
        for c in raw_columns {
            let name = one_line(c.as_str().or_else(|| c.get("name").and_then(Value::as_str)).unwrap_or(""), 60);
            if name.is_empty() {
                bail!("every column needs a name");
            }
            let kind = c.get("type").and_then(Value::as_str).unwrap_or("text").to_string();
            if !["text", "number", "date", "check", "choice"].contains(&kind.as_str()) {
                bail!("column '{name}': type must be text, number, date, check or choice");
            }
            let options: Vec<String> = if kind == "choice" { c.get("options").and_then(Value::as_array).into_iter().flatten().filter_map(Value::as_str).map(|o| one_line(o, 60)).filter(|o| !o.is_empty()).take(30).collect() } else { vec![] };
            if kind == "choice" && options.is_empty() {
                bail!("column '{name}': a choice needs options");
            }
            columns.push(Column { name, kind, options });
        }
        let raw_rows = match v.get("rows") {
            None | Some(Value::Null) => &[][..],
            Some(Value::Array(rows)) => rows,
            Some(_) => bail!("rows must be a list of lists"),
        };
        if raw_rows.len() > MAX_ROWS {
            bail!("a tracker has at most {MAX_ROWS} rows");
        }
        let mut rows = vec![];
        for (n, raw) in raw_rows.iter().enumerate() {
            let Some(cells) = raw.as_array() else { bail!("row {} must be a list of cells in the order of the columns", n + 1) };
            if cells.len() > columns.len() {
                bail!("row {} has more cells than there are columns", n + 1);
            }
            let row = columns.iter().enumerate().map(|(i, c)| cell_text(cells.get(i).unwrap_or(&Value::Null), c.kind == "check")).collect::<Result<Vec<_>>>()?;
            rows.push(row);
        }
        Ok(Tracker { columns, rows })
    }

    /// For a spreadsheet. A cell a spreadsheet would run as a formula is kept as text.
    pub fn csv(&self) -> String {
        fn field(text: &str) -> String {
            let first = text.trim_start_matches([' ', '\u{a0}', '\u{3000}']);
            let formula = first.starts_with(['=', '+', '-', '@', '\t', '\r', '\n', '＝', '＋', '－', '＠']) && first.parse::<f64>().is_err();
            let text = if formula { format!("'{text}") } else { text.to_string() };
            if text.contains([',', ';', '\t', '"', '\n', '\r']) { format!("\"{}\"", text.replace('"', "\"\"")) } else { text }
        }
        let mut out = self.columns.iter().map(|c| field(&c.name)).collect::<Vec<_>>().join(",");
        for row in &self.rows {
            out.push_str("\r\n");
            out.push_str(&row.iter().map(|c| field(c)).collect::<Vec<_>>().join(","));
        }
        out.push_str("\r\n");
        out
    }
}

// ---------- pages ----------

/// What a page may not hold. The policy and the app stop all of these anyway; refusing them tells the
/// bot to write the page another way, instead of leaving the owner with one that looks broken.
const NOT_IN_A_PAGE: &[(&str, &str)] = &[
    ("<script", "scripts"),
    ("javascript:", "scripts"),
    ("<iframe", "frames"),
    ("<frame", "frames"),
    ("<object", "embedded objects"),
    ("<embed", "embedded objects"),
    ("<link", "linked files"),
    ("<base", "a base address"),
    ("<form", "forms"),
    ("http-equiv", "http-equiv"),
    ("@import", "imported styles"),
];

fn check_page(html: &str) -> Result<()> {
    let lower = html.to_ascii_lowercase();
    if let Some((_, what)) = NOT_IN_A_PAGE.iter().find(|(needle, _)| lower.contains(needle)) {
        bail!("a page can't have {what}: it is HTML and CSS that run no code and load nothing. Write everything into the page itself");
    }
    static REMOTE: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let remote = REMOTE.get_or_init(|| regex::Regex::new(r#"(src(set)?\s*=\s*["']?\s*|url\(\s*["']?\s*)(https?:)?//"#).unwrap());
    if remote.is_match(&lower) {
        bail!("a page can't load pictures, fonts or anything else from the web. Use data: addresses, CSS or inline SVG");
    }
    Ok(())
}

/// Nothing runs, nothing loads, nothing is sent.
pub const PAGE_POLICY: &str = "default-src 'none'; style-src 'unsafe-inline'; img-src data:; font-src data:; media-src data:; base-uri 'none'; form-action 'none'";

const TAGS: &[&str] = &[
    "a", "abbr", "article", "aside", "b", "blockquote", "br", "caption", "cite", "code", "col", "colgroup", "dd", "del", "details", "dfn", "div", "dl", "dt", "em", "figcaption", "figure", "footer", "h1", "h2",
    "h3", "h4", "h5", "h6", "header", "hr", "i", "img", "ins", "kbd", "li", "main", "mark", "nav", "ol", "p", "pre", "q", "s", "samp", "section", "small", "span", "strong", "style", "sub", "summary", "sup", "table",
    "tbody", "td", "tfoot", "th", "thead", "time", "tr", "u", "ul", "var", "wbr",
    // Drawings.
    "svg", "g", "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan", "defs", "linearGradient", "radialGradient", "stop", "clipPath",
];

const ATTRIBUTES: &[&str] = &[
    "class", "style", "title", "lang", "dir", "role", "aria-label", "aria-hidden", "width", "height", "colspan", "rowspan", "scope", "span", "start", "reversed", "open", "datetime", "alt", "id",
    // Drawings.
    "viewBox", "preserveAspectRatio", "d", "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "dx", "dy", "points", "transform", "fill", "fill-opacity", "fill-rule", "stroke", "stroke-width",
    "stroke-linecap", "stroke-linejoin", "stroke-dasharray", "stroke-dashoffset", "stroke-opacity", "opacity", "offset", "stop-color", "stop-opacity", "gradientUnits", "gradientTransform", "text-anchor",
    "dominant-baseline", "font-size", "font-weight", "font-family", "letter-spacing", "clip-path",
];

/// A page ready to be shown: the whole document, and where its links go. The addresses are not in the
/// document. Its links say `heron-page-link:0`, `heron-page-link:1`, and the app looks the address up here and asks.
/// They are not `#0`: a web view moves within a page without waiting for the app, and tells it only once.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ShownPage {
    pub html: String,
    pub links: Vec<String>,
}

/// Read what the bot wrote with an HTML parser and keep only the listed tags and attributes. Done each
/// time a page is shown or exported. Heron's own complete head comes before what is left.
pub fn page_document(html: &str) -> Result<ShownPage> {
    check_page(html)?;
    let links = std::sync::Arc::new(std::sync::Mutex::new(Vec::<String>::new()));
    let found = links.clone();
    let mut cleaner = ammonia::Builder::empty();
    cleaner
        .tags(TAGS.iter().copied().collect())
        .clean_content_tags(["script", "title", "template", "noscript", "iframe", "object"].into())
        .generic_attributes(ATTRIBUTES.iter().copied().collect())
        .tag_attributes([("a", ["href"].into()), ("img", ["src"].into())].into())
        .url_schemes(["http", "https", "data"].into())
        // The filter below has the last word on every address, and the links it writes are Heron's own.
        .url_relative(ammonia::UrlRelative::PassThrough)
        .strip_comments(true)
        .link_rel(None)
        .attribute_filter(move |tag, name, value| match (tag, name) {
            ("a", "href") => {
                let address = link_address(value)?;
                let mut links = found.lock().unwrap_or_else(|e| e.into_inner());
                links.push(address);
                Some(format!("{PAGE_LINK}{}", links.len() - 1).into())
            }
            ("img", "src") => value.trim_start().to_ascii_lowercase().starts_with("data:image/").then(|| value.into()),
            (_, "href" | "src") => None,
            _ => Some(value.into()),
        });
    let clean = cleaner.clean(html).to_string();
    // The parser took these out. If one is there all the same, the page is not shown.
    let lower = clean.to_ascii_lowercase();
    if ["<link", "<meta", "<base", "<script", "<iframe", "<object", "<embed", "<form", "http-equiv", "<!--"].iter().any(|t| lower.contains(t)) {
        bail!("this page could not be made safe to show");
    }
    let links = links.lock().unwrap_or_else(|e| e.into_inner()).clone();
    Ok(ShownPage {
        html: format!("<!doctype html><html><head><meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"{PAGE_POLICY}\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\"><style>body{{font:15px/1.5 -apple-system,system-ui,sans-serif;margin:24px}}</style></head><body>{clean}</body></html>"),
        links,
    })
}

/// Heron's own scheme for the links of a page. Nothing on the computer opens it.
const PAGE_LINK: &str = "heron-page-link:";

/// The address of a link the owner may be asked about: a web address, with no user name in it.
fn link_address(raw: &str) -> Option<String> {
    let url = url::Url::parse(raw.trim()).ok()?;
    (matches!(url.scheme(), "http" | "https") && url.host_str().is_some() && url.username().is_empty() && url.password().is_none()).then(|| url.to_string())
}

/// The page as a file. Another app opens it, so its links are written out as text and none can be clicked.
fn exported_page(html: &str) -> Result<String> {
    let mut page = page_document(html)?;
    if page.links.is_empty() {
        return Ok(page.html);
    }
    for i in 0..page.links.len() {
        page.html = page.html.replace(&format!(" href=\"{PAGE_LINK}{i}\""), "");
    }
    let list: String = page.links.iter().map(|l| format!("<li>{}</li>", ammonia::clean_text(l))).collect();
    Ok(page.html.replacen("</body></html>", &format!("<hr><p>Links on this page</p><ol>{list}</ol></body></html>"), 1))
}

/// The words on a page, for its preview.
fn page_words(html: &str) -> String {
    static HIDDEN: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    static TAG: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    let hidden = HIDDEN.get_or_init(|| regex::Regex::new(r"(?is)<style.*?</style\s*>|<head.*?</head\s*>|<!--.*?-->|<svg.*?</svg\s*>").unwrap());
    let tag = TAG.get_or_init(|| regex::Regex::new(r"(?s)<[^>]*>").unwrap());
    let text = hidden.replace_all(html, " ");
    let text = tag.replace_all(&text, "\n");
    let text = text.replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"").replace("&#39;", "'").replace("&amp;", "&");
    text.lines().map(|l| l.split_whitespace().collect::<Vec<_>>().join(" ")).filter(|l| !l.is_empty()).collect::<Vec<_>>().join("\n")
}

// ---------- saving ----------

fn one_line(text: &str, max: usize) -> String {
    let (clean, _) = crate::hidden_text::strip(text);
    let flat: String = clean.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    flat.split_whitespace().collect::<Vec<_>>().join(" ").chars().take(max).collect()
}

/// Content checked and made ready to keep.
#[derive(Debug, PartialEq, Eq)]
pub struct Checked {
    pub title: String,
    pub content: String,
    pub preview: String,
}

pub fn check(kind: Kind, title: &str, content: &str) -> Result<Checked> {
    let title = one_line(title, MAX_TITLE_CHARS);
    if title.is_empty() {
        bail!("give it a title");
    }
    if content.trim().is_empty() {
        bail!("the content is empty");
    }
    if content.len() > MAX_CONTENT_BYTES {
        bail!("the content is over {} KB", MAX_CONTENT_BYTES / 1024);
    }
    let (content, preview) = match kind {
        Kind::Document => {
            let words = markdown::parse(content).iter().map(|b| if let markdown::Block::Code(c) = b { c.clone() } else { markdown::plain(b.spans()) }).filter(|l| !l.trim().is_empty()).collect::<Vec<_>>();
            // The card shows the title already.
            let skip = usize::from(words.first().is_some_and(|w| w.trim().eq_ignore_ascii_case(&title)));
            (content.to_string(), words[skip..].join("\n"))
        }
        Kind::Tracker => {
            let t = Tracker::parse(content)?;
            let line = |cells: Vec<&str>| cells.join("\t");
            let mut preview = line(t.columns.iter().take(3).map(|c| c.name.as_str()).collect());
            for row in t.rows.iter().take(4) {
                let cells = row.iter().zip(&t.columns).take(3).map(|(cell, c)| match (c.kind.as_str(), cell.as_str()) {
                    ("check", "true") => "✓",
                    ("check", _) => "–",
                    (_, text) => text,
                });
                preview.push('\n');
                preview.push_str(&line(cells.map(|c| c.lines().next().unwrap_or("")).collect()));
            }
            let content = serde_json::to_string(&t)?;
            if content.len() > MAX_CONTENT_BYTES {
                bail!("the content is over {} KB", MAX_CONTENT_BYTES / 1024);
            }
            (content, preview)
        }
        Kind::Page => {
            page_document(content)?;
            (content.to_string(), page_words(content))
        }
    };
    let preview = crate::hidden_text::strip(&preview).0.chars().take(PREVIEW_CHARS).collect();
    Ok(Checked { title, content, preview })
}

/// The owner's own change, over the version they saw. What it may hold is checked like a bot's.
pub fn owner_edit(store: &Store, id: i64, base: i64, title: Option<&str>, content: Option<&str>) -> Result<Option<i64>> {
    let (Some(a), Some((old_title, old_content))) = (store.artifact(id)?, store.artifact_content(id, Some(base))?) else { return Ok(None) };
    let c = check(Kind::parse(&a.kind)?, title.unwrap_or(&old_title), content.unwrap_or(&old_content))?;
    let run_id = if c.title == old_title && only_ticks(&old_content, &c.content) { crate::store::artifacts::TICKED } else { "" };
    store.update_artifact(id, base, &Draft { title: &c.title, content: &c.content, preview: &c.preview, outside: false, secret: false, by_owner: true, run_id })
}

/// The same change from a paired phone. A phone fills in and ticks off; a page's HTML and the title are
/// changed at the Mac.
pub fn phone_edit(store: &Store, id: i64, base: i64, content: &str) -> Result<Option<i64>> {
    let Some(a) = store.artifact(id)? else { return Ok(None) };
    if a.kind == Kind::Page.as_str() {
        bail!("Ask Heron to change this page, or change it at the computer.");
    }
    owner_edit(store, id, base, None, Some(content))
}

/// The two states of a line of a Markdown list that can be ticked: the line without its tick, and whether it is ticked.
fn tick_line(line: &str) -> Option<(String, bool)> {
    let text = line.trim_start();
    let bullet = ["- ", "* ", "+ "].iter().find(|b| text.starts_with(**b))?;
    let rest = &text[bullet.len()..];
    let on = match rest.get(..4)? {
        "[ ] " => false,
        "[x] " | "[X] " => true,
        _ => return None,
    };
    Some((format!("{}{bullet}{}", &line[..line.len() - text.len()], &rest[4..]), on))
}

/// Whether two contents differ in nothing but check boxes and choices.
fn only_ticks(old: &str, new: &str) -> bool {
    if let (Ok(old), Ok(new)) = (Tracker::parse(old), Tracker::parse(new)) {
        let same = |(a, b): (&Vec<String>, &Vec<String>)| old.columns.iter().zip(a.iter().zip(b)).all(|(c, (a, b))| a == b || matches!(c.kind.as_str(), "check" | "choice"));
        return old.columns == new.columns && old.rows.len() == new.rows.len() && old.rows.iter().zip(&new.rows).all(same);
    }
    let same = |(a, b): (&str, &str)| a == b || matches!((tick_line(a), tick_line(b)), (Some((a, _)), Some((b, _))) if a == b);
    old.lines().count() == new.lines().count() && old.lines().zip(new.lines()).all(same)
}

/// How many things can be ticked off, and how many are. None when there is nothing to tick.
pub fn ticks(kind: &str, content: &str) -> Option<(usize, usize)> {
    let boxes: Vec<bool> = match kind {
        "tracker" => {
            let t = Tracker::parse(content).ok()?;
            let at = t.columns.iter().position(|c| c.kind == "check")?;
            t.rows.iter().map(|r| r[at] == "true").collect()
        }
        "document" => content.lines().filter_map(tick_line).map(|(_, on)| on).collect(),
        _ => vec![],
    };
    (!boxes.is_empty()).then(|| (boxes.iter().filter(|on| **on).count(), boxes.len()))
}

/// Put an earlier version back, as a new one.
pub fn restore(store: &Store, id: i64, base: i64, version: i64) -> Result<Option<i64>> {
    let Some((title, content)) = store.artifact_content(id, Some(version))? else { return Ok(None) };
    let Some(a) = store.artifact(id)? else { return Ok(None) };
    let c = check(Kind::parse(&a.kind)?, &title, &content)?;
    store.update_artifact(id, base, &Draft { title: &c.title, content: &c.content, preview: &c.preview, outside: false, secret: false, by_owner: true, run_id: crate::store::artifacts::RESTORED })
}

/// A file made from an artifact, in one of the formats its kind has.
pub fn export(kind: Kind, title: &str, content: &str, format: &str) -> Result<Vec<u8>> {
    Ok(match (kind, format) {
        (Kind::Document, "md") => content.as_bytes().to_vec(),
        (Kind::Document, "docx") => office::render(content, office::Format::Docx, title)?,
        (Kind::Document, "pdf") => office::render(content, office::Format::Pdf, title)?,
        (Kind::Tracker, "csv") => Tracker::parse(content)?.csv().into_bytes(),
        (Kind::Page, "html") => exported_page(content)?.into_bytes(),
        _ => bail!("a {} can't be exported as {format}", kind.as_str()),
    })
}

// ---------- tools ----------

/// What one call of a reading tool brought in: outside content, and a credential. Decided from the
/// artifacts' own marks, never from the words of the result.
pub fn marks_of_call(store: &Store, tool: &str, args: &Value) -> (bool, bool) {
    match tool {
        "read_artifact" => opt_i64(args, "id").map_or((true, true), |id| store.artifact_marks(id)),
        "list_artifacts" if opt_bool(args, "include_outside") => store.artifacts().map_or((true, true), |all| (all.iter().any(|a| a.outside), all.iter().any(|a| a.secret))),
        _ => (false, false),
    }
}

/// What the conversation has read goes with what it writes.
fn bot_draft<'a>(c: &'a Checked, ctx: &ToolCtx, run_id: &'a str) -> Draft<'a> {
    Draft { title: &c.title, content: &c.content, preview: &c.preview, outside: ctx.tainted.load(Ordering::SeqCst), secret: crate::egress::gate::holds_secret(ctx), by_owner: false, run_id }
}

fn run_id() -> String {
    crate::agent::current_run().map(|r| r.run_id.clone()).unwrap_or_default()
}

async fn create(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let kind = Kind::parse(arg_str(args, "kind")?)?;
    let c = check(kind, arg_str(args, "title")?, &content_arg(args)?)?;
    let task = opt_i64(args, "task_id");
    if let Some(task) = task {
        if !ctx.store.list_tasks(None)?.iter().any(|t| t.id == task) {
            bail!("no task #{task}");
        }
    }
    let id = ctx.store.create_artifact(kind.as_str(), &ctx.session_id, task, &bot_draft(&c, ctx, &run_id()))?;
    Ok(format!("made artifact #{id} (version 1). The user sees it under this conversation and in Artifacts, so don't repeat its content in your reply."))
}

async fn update(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let id = opt_i64(args, "id").ok_or_else(|| anyhow::anyhow!("missing artifact id"))?;
    let base = opt_i64(args, "version").ok_or_else(|| anyhow::anyhow!("missing the version you last read"))?;
    let Some(a) = ctx.store.artifact(id)? else { bail!("no artifact #{id}") };
    let c = check(Kind::parse(&a.kind)?, opt_str(args, "title").unwrap_or(&a.title), &content_arg(args)?)?;
    match ctx.store.update_artifact(id, base, &bot_draft(&c, ctx, &run_id()))? {
        Some(version) => Ok(format!("updated artifact #{id} (now version {version}). The user can put an earlier version back.")),
        None => bail!("no artifact #{id}"),
    }
}

/// Models give a tracker as a JSON object as often as text.
fn content_arg(args: &Value) -> Result<String> {
    match args.get("content") {
        Some(v @ Value::Object(_)) => Ok(v.to_string()),
        _ => Ok(arg_str(args, "content")?.to_string()),
    }
}

async fn read(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let id = opt_i64(args, "id").ok_or_else(|| anyhow::anyhow!("missing artifact id"))?;
    let (Some(a), Some((title, content))) = (ctx.store.artifact(id)?, ctx.store.artifact_content(id, None)?) else { bail!("no artifact #{id}") };
    Ok(format!("artifact #{id} [{}] version {}: {title}\n\n{content}", a.kind, a.version))
}

async fn list(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let all = ctx.store.artifacts()?;
    let with_outside = opt_bool(args, "include_outside");
    let marked = |a: &Artifact| a.outside || a.secret;
    let left_out = all.iter().filter(|a| marked(a)).count();
    let shown: Vec<&Artifact> = all.iter().filter(|a| with_outside || !marked(a)).take(100).collect();
    let mut out = String::new();
    if shown.is_empty() {
        out.push_str("no artifacts");
    }
    out.push_str(&shown.iter().map(|a| format!("#{} [{}] {} (version {}, changed {})", a.id, a.kind, a.title, a.version, crate::util::fmt_ts(a.updated_at))).collect::<Vec<_>>().join("\n"));
    if !with_outside && left_out > 0 {
        out.push_str(&format!("\n({left_out} more made after reading outside content or a credential; include_outside lists them, and marks this conversation the same way)"));
    }
    Ok(out)
}

fn detail(what: &str, a: &Value) -> String {
    let mut out = what.to_string();
    for key in ["kind", "title", "version", "task_id"] {
        if let Some(v) = a.get(key).filter(|v| !v.is_null()) {
            let text = v.as_str().map(str::to_string).unwrap_or_else(|| v.to_string()).replace(['\n', '\r'], " ⏎ ");
            out.push_str(&format!("\n{key}: {text}"));
        }
    }
    out.push_str("\n\n");
    out.push_str(&content_arg(a).unwrap_or_default());
    out
}

/// The card for a change: which version, what changes line by line, then the whole new content. A long card is
/// cut at its end, so the change comes first.
fn update_detail(a: &Value, ctx: &ToolCtx) -> String {
    let what = format!("Change artifact #{}", text_of(a, "id"));
    let now = opt_i64(a, "id").and_then(|id| ctx.store.artifact_content(id, None).ok().flatten());
    let (Some((_, before)), Ok(after)) = (now, content_arg(a)) else { return detail(&what, a) };
    let lines = |t: &str| Tracker::parse(t).map(|t| t.csv()).unwrap_or_else(|_| t.to_string());
    let d = crate::run_diff::compare("artifact", Some(lines(&before).as_bytes()), Some(lines(&after).as_bytes()));
    let change = format!("{what}\n\nWhat changes ({} added, {} removed):\n{}", d.added, d.removed, d.note.unwrap_or_else(|| d.lines.join("\n")));
    detail(&format!("{change}\n\nAll of it:"), a)
}

/// A change to what the owner wrote last asks the way a change to one of their files does.
fn update_risk(a: &Value, ctx: &ToolCtx) -> Effect {
    match opt_i64(a, "id").map(|id| ctx.store.artifact(id)) {
        Some(Ok(Some(found))) if !found.owner_edited => Effect::LocalStateWrite,
        Some(Ok(None)) => Effect::LocalStateWrite, // nothing to change: the call says so
        _ => Effect::WorkspaceWrite,
    }
}

fn text_of(a: &Value, key: &str) -> String {
    a.get(key).map(|v| v.as_str().map(str::to_string).unwrap_or_else(|| v.to_string())).unwrap_or_default()
}

const CONTENT_HELP: &str = "document: Markdown. tracker: JSON {\"columns\":[{\"name\":\"Item\",\"type\":\"text\"},{\"name\":\"Status\",\"type\":\"choice\",\"options\":[\"Open\",\"Done\"]}],\"rows\":[[\"Paint\",\"Open\"]]}, with type text, number, date (YYYY-MM-DD), check or choice. page: HTML with its CSS inside; no scripts, forms or anything loaded from the web.";

pub fn tools() -> Vec<FnTool> {
    vec![
        FnTool {
            name: "create_artifact",
            description: "Make something the user keeps in Heron and comes back to: a document (plan, report, notes), a tracker (a table they can edit and tick off, on their phone too: best for a checklist, with a check column) or a page (a designed one-page view). It opens inside the app. Use it for finished things worth keeping, not for short answers. For a Word, PDF or other file in the working folder use create_document or write_file.",
            parameters: schema(
                json!({
                    "kind": {"type": "string", "enum": ["document", "tracker", "page"]},
                    "title": {"type": "string", "description": "Short and plain"},
                    "content": {"type": "string", "description": CONTENT_HELP},
                    "task_id": {"type": "integer", "description": "The task on the user's list this is for, if there is one"}
                }),
                &["kind", "title", "content"],
            ),
            summary: |a| text_of(a, "title"),
            risk: |_, _| Effect::LocalStateWrite,
            detail: Some(|a, _| detail("Make an artifact", a)),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(create(a, c)),
        },
        FnTool {
            name: "update_artifact",
            description: "Save a new version of an artifact. Read it first with read_artifact, because the user may have changed it, and give the whole new content. Keep what the user ticked, picked and added unless they ask otherwise. Earlier versions are kept.",
            parameters: schema(
                json!({
                    "id": {"type": "integer"},
                    "version": {"type": "integer", "description": "The version you last read or saved"},
                    "content": {"type": "string", "description": "The whole new content, in the same form as before"},
                    "title": {"type": "string", "description": "Only to rename it"}
                }),
                &["id", "version", "content"],
            ),
            summary: |a| format!("#{} {}", text_of(a, "id"), text_of(a, "title")).trim_end().to_string(),
            risk: update_risk,
            detail: Some(update_detail),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(update(a, c)),
        },
        FnTool {
            name: "read_artifact",
            description: "Read an artifact's current version. One made with outside content marks this conversation as outside content.",
            parameters: schema(json!({"id": {"type": "integer"}}), &["id"]),
            summary: |a| format!("#{}", text_of(a, "id")),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(read(a, c)),
        },
        FnTool {
            name: "list_artifacts",
            description: "List the documents, trackers and pages kept in Heron, last changed first.",
            parameters: schema(json!({"include_outside": {"type": "boolean", "description": "Also list those made after reading outside content or a credential"}}), &[]),
            summary: |_| String::new(),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(list(a, c)),
        },
    ]
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store::artifacts::{ArtifactChanged, KEEP_VERSIONS};

    fn ctx(store: &Store, tainted: bool) -> ToolCtx {
        let mut c = crate::permissions::test_ctx(tainted);
        c.store = store.clone();
        c.session_id = if tainted { "dirty".into() } else { "clean".into() };
        c
    }

    const TRACKER: &str = r#"{"columns":["Item",{"name":"Done","type":"check"},{"name":"Cost","type":"number"}],"rows":[["Paint",true,12.5],["=HYPERLINK(1)","no"]]}"#;

    #[tokio::test]
    async fn a_bot_makes_reads_and_changes_one_and_the_old_version_stays() {
        let s = Store::in_memory().unwrap();
        let c = ctx(&s, false);
        let task = s.add_task("Plan the trip", "", 2, None).unwrap();
        let said = create(&json!({"kind": "document", "title": "Trip\nplan", "content": "# Trip plan\n\nPack **light**.", "task_id": task}), &c).await.unwrap();
        assert!(said.contains("#1") && said.contains("version 1"), "{said}");
        let a = s.artifact(1).unwrap().unwrap();
        assert_eq!((a.title.as_str(), a.preview.as_str(), a.version, a.outside, a.task_id), ("Trip plan", "Pack light.", 1, false, Some(task)));
        let read1 = read(&json!({"id": 1}), &c).await.unwrap();
        assert!(read1.contains("Pack **light**."), "{read1}");
        update(&json!({"id": 1, "version": 1, "content": "Pack more."}), &c).await.unwrap();
        // A second writer who saw version 1 is told, and nothing is lost.
        let late = update(&json!({"id": 1, "version": 1, "content": "Pack nothing."}), &c).await.unwrap_err();
        assert_eq!(late.downcast_ref::<ArtifactChanged>(), Some(&ArtifactChanged(2)));
        assert_eq!(s.artifact_content(1, None).unwrap().unwrap(), ("Trip plan".into(), "Pack more.".into()));
        assert_eq!(restore(&s, 1, 2, 1).unwrap(), Some(3));
        assert!(s.artifact_content(1, None).unwrap().unwrap().1.contains("light"));
        assert_eq!(s.artifact_versions(1).unwrap().iter().map(|v| (v.version, v.by_owner)).collect::<Vec<_>>(), [(3, true), (2, false), (1, false)]);
        for bad in [json!({"kind": "deck", "title": "x", "content": "x"}), json!({"kind": "document", "title": " ", "content": "x"}), json!({"kind": "document", "title": "x", "content": " "}), json!({"kind": "document", "title": "x", "content": "x", "task_id": 99})] {
            assert!(create(&bad, &c).await.is_err(), "{bad}");
        }
        assert!(update(&json!({"id": 9, "version": 1, "content": "x"}), &c).await.is_err());
    }

    #[tokio::test]
    async fn the_outside_mark_is_never_lost() {
        let s = Store::in_memory().unwrap();
        let (clean, dirty) = (ctx(&s, false), ctx(&s, true));
        create(&json!({"kind": "document", "title": "Clean", "content": "a"}), &clean).await.unwrap();
        create(&json!({"kind": "document", "title": "From the web", "content": "b"}), &dirty).await.unwrap();
        // The plain list neither names it nor taints. The full one does both.
        let plain = list(&json!({}), &clean).await.unwrap();
        assert!(!plain.contains("From the web") && plain.contains("1 more"), "{plain}");
        let full = list(&json!({"include_outside": true}), &clean).await.unwrap();
        assert!(full.contains("From the web"));
        assert_eq!(marks_of_call(&s, "list_artifacts", &json!({"include_outside": true})), (true, false));
        for (args, want) in [(json!({"id": 1}), (false, false)), (json!({"id": 2}), (true, false)), (json!({"id": 99}), (true, true)), (json!({}), (true, true))] {
            assert_eq!(marks_of_call(&s, "read_artifact", &args), want, "{args}");
        }
        // A clean update, the owner's edit and a restore keep it; one dirty update sets it for good.
        update(&json!({"id": 2, "version": 1, "content": "c"}), &clean).await.unwrap();
        owner_edit(&s, 2, 2, Some("Mine"), None).unwrap();
        restore(&s, 2, 3, 1).unwrap();
        assert!(s.artifact(2).unwrap().unwrap().outside);
        update(&json!({"id": 1, "version": 1, "content": "d"}), &dirty).await.unwrap();
        restore(&s, 1, 2, 1).unwrap();
        assert!(s.artifact(1).unwrap().unwrap().outside);
        assert!(s.with_conn(|c| Ok(c.execute("UPDATE artifacts SET outside=0", [])?)).is_err(), "not even by hand");
    }

    #[tokio::test]
    async fn a_credential_the_conversation_read_marks_what_it_writes() {
        let s = Store::in_memory().unwrap();
        let c = ctx(&s, false);
        create(&json!({"kind": "document", "title": "Before", "content": "a"}), &c).await.unwrap();
        crate::egress::gate::note_secret(&c);
        create(&json!({"kind": "document", "title": "After", "content": "b"}), &c).await.unwrap();
        assert_eq!((s.artifact_marks(1), s.artifact_marks(2)), ((false, false), (false, true)));
        assert!(!list(&json!({}), &c).await.unwrap().contains("After"));
        owner_edit(&s, 2, 1, None, Some("mine")).unwrap();
        assert_eq!(s.artifact_marks(2), (false, true));
    }

    #[tokio::test]
    async fn changing_what_the_owner_wrote_asks_like_a_file_and_shows_the_change() {
        let s = Store::in_memory().unwrap();
        let c = ctx(&s, false);
        create(&json!({"kind": "document", "title": "Plan", "content": "one\ntwo"}), &c).await.unwrap();
        let change = json!({"id": 1, "version": 2, "content": "one\nthree"});
        assert_eq!(update_risk(&change, &c), Effect::LocalStateWrite);
        owner_edit(&s, 1, 1, None, Some("one\nmine")).unwrap();
        assert_eq!(update_risk(&change, &c), Effect::WorkspaceWrite);
        let card = update_detail(&change, &c);
        assert!(card.contains("version: 2") && card.contains("-mine") && card.contains("+three") && card.contains("1 added, 1 removed"), "{card}");
        assert!(card.find("-mine").unwrap() < card.find("one\nthree").unwrap(), "a long card is cut at its end: {card}");
    }

    #[tokio::test]
    async fn ticking_leaves_heron_free_to_keep_it_up_to_date() {
        let s = Store::in_memory().unwrap();
        let c = ctx(&s, false);
        create(&json!({"kind": "tracker", "title": "Trip", "content": TRACKER}), &c).await.unwrap();
        create(&json!({"kind": "document", "title": "Plan", "content": "# Day 1\n- [ ] Castle\n  - [x] Tram"}), &c).await.unwrap();
        let ticked = TRACKER.replace("\"no\"", "\"yes\"");
        assert_eq!(phone_edit(&s, 1, 1, &ticked).unwrap(), Some(2));
        assert_eq!(phone_edit(&s, 2, 1, "# Day 1\n- [x] Castle\n  - [x] Tram").unwrap(), Some(2));
        let change = |id: i64| json!({"id": id, "version": 2, "content": "x"});
        for id in [1, 2] {
            assert!(!s.artifact(id).unwrap().unwrap().owner_edited);
            assert_eq!(update_risk(&change(id), &c), Effect::LocalStateWrite);
            assert!(s.artifact_versions(id).unwrap()[0].by_owner);
        }
        // Ticks a moment apart are one version. Words are the owner's, and stay so through a tick.
        assert_eq!(phone_edit(&s, 2, 2, "# Day 1\n- [ ] Castle\n  - [x] Tram").unwrap(), Some(3));
        assert_eq!(s.artifact_versions(2).unwrap().len(), 2);
        assert_eq!(phone_edit(&s, 2, 3, "# Day 1\n- [ ] Castle, early\n  - [x] Tram").unwrap(), Some(4));
        phone_edit(&s, 2, 4, "# Day 1\n- [x] Castle, early\n  - [x] Tram").unwrap();
        assert!(s.artifact(2).unwrap().unwrap().owner_edited);
        assert_eq!(update_risk(&change(2), &c), Effect::WorkspaceWrite);
        create(&json!({"kind": "page", "title": "Week", "content": "<p>x</p>"}), &c).await.unwrap();
        assert!(phone_edit(&s, 3, 1, "<p>y</p>").is_err(), "a phone doesn't write HTML");
        assert_eq!(phone_edit(&s, 9, 1, "x").unwrap(), None);
    }

    #[test]
    fn what_can_be_ticked_is_counted() {
        assert_eq!(ticks("tracker", &check(Kind::Tracker, "t", TRACKER).unwrap().content), Some((1, 2)));
        assert_eq!(ticks("document", "- [x] a\n* [ ] b\n- c\n[x] d"), Some((1, 2)));
        assert_eq!((ticks("document", "- c"), ticks("page", "- [x] a"), ticks("tracker", r#"{"columns":["a"]}"#)), (None, None, None));
        assert!(!only_ticks("- [ ] a", "- [ ] b") && !only_ticks("- [ ] a", "- [ ] a\nb") && !only_ticks("- [ ] a", "* [x] a") && !only_ticks("- é", "- [ ] é"));
    }

    #[test]
    fn trackers_are_checked_and_exported_without_formulas() {
        let c = check(Kind::Tracker, "Costs", TRACKER).unwrap();
        let t = Tracker::parse(&c.content).unwrap();
        assert_eq!(t.rows, [["Paint", "true", "12.5"], ["=HYPERLINK(1)", "false", ""]]);
        assert_eq!(c.preview, "Item\tDone\tCost\nPaint\t✓\t12.5\n=HYPERLINK(1)\t–\t");
        assert_eq!(check(Kind::Tracker, "Costs", &c.content).unwrap(), c, "saving what was read changes nothing");
        assert_eq!(t.csv(), "Item,Done,Cost\r\nPaint,true,12.5\r\n'=HYPERLINK(1),false,\r\n");
        let odd = Tracker { columns: t.columns.clone(), rows: vec![vec!["a \"b\", c".into(), "-5".into(), "-cmd".into()]] };
        assert!(odd.csv().ends_with("\"a \"\"b\"\", c\",-5,'-cmd\r\n"), "{}", odd.csv());
        let split = Tracker { columns: t.columns.clone(), rows: vec![vec!["a;=cmd".into(), "b\t=cmd".into(), String::new()]] };
        assert!(split.csv().ends_with("\"a;=cmd\",\"b\t=cmd\",\r\n"), "{}", split.csv());
        for bad in ["nope", "{}", r#"{"columns":[]}"#, r#"{"columns":[""]}"#, r#"{"columns":[{"name":"a","type":"file"}]}"#, r#"{"columns":[{"name":"a","type":"choice"}]}"#, r#"{"columns":["a"],"rows":[["1","2"]]}"#, r#"{"columns":["a"],"rows":[[{}]]}"#, r#"{"columns":["a"],"rows":"x"}"#] {
            assert!(Tracker::parse(bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn a_page_that_would_run_or_load_something_is_refused() {
        for bad in ["<SCRIPT>x</SCRIPT>", "<a href='javascript:x'>", "<iframe src=x>", "<form action=x>", "<meta HTTP-EQUIV=refresh content='0;url=https://x'>", "<link rel=dns-prefetch href=//x>", "<base href=x>", "<img src=\"https://x.example/a.png\">", "<img src=//x>", "<p style=\"background:url( 'https://x')\">", "<style>@import 'x'</style>"] {
            assert!(check(Kind::Page, "p", bad).is_err(), "{bad}");
        }
        let html = "<style>h1{color:teal}</style><h1>Week &amp; plan</h1><a href=\"https://example.com\">more</a><img src=\"data:image/png;base64,AA\">";
        let c = check(Kind::Page, "p", html).unwrap();
        assert_eq!(c.preview, "Week & plan\nmore");
        let shown = page_document(&c.content).unwrap();
        assert!(shown.html.find("Content-Security-Policy").unwrap() < shown.html.find("teal").unwrap(), "the policy comes before anything the bot wrote");
        assert!(shown.html.contains("default-src 'none'") && shown.html.contains("data:image/png"));
        assert_eq!(shown.links, ["https://example.com/"]);
        assert!(shown.html.contains("href=\"heron-page-link:0\"") && !shown.html.contains("example.com"), "{}", shown.html);
        assert!(!exported_page("<p><a href=\"https://example.com/a\">a</a></p>").unwrap().contains("heron-page-link"), "a file has no links of Heron's own");
        let file = String::from_utf8(export(Kind::Page, "p", html, "html").unwrap()).unwrap();
        assert!(file.contains("<li>https:") && file.contains(PAGE_POLICY), "{file}");
    }

    #[test]
    fn only_listed_tags_and_attributes_are_shown() {
        // Its own head, a closed body and an open comment do not get past Heron's head.
        for html in ["</body></html><p>x</p>", "<!doctype html><html><head><title>gone</title><meta charset=utf-8></head><body onload=a()><p>x</p></body>", "<p>x</p><!-- open", "<p>x</p><style>p{}</style><svg><style>&lt;/style>&lt;p title=y></style></svg>"] {
            let shown = page_document(html).unwrap().html;
            assert_eq!((shown.matches("<head>").count(), shown.matches("</body>").count()), (1, 1), "{shown}");
            assert!(shown.contains("<p>x</p>") && !shown.contains("gone") && !shown.contains("onload") && !shown.contains("<!--"), "{shown}");
        }
        let shown = page_document("<a href=\"https://me:pw@x.example/\">a</a><a href=\"file:///etc/passwd\" ping=\"https://x\" target=_blank>b</a><a href=\"/local\">c</a><svg viewBox=\"0 0 1 1\"><a xlink:href=\"https://x.example\"><path d=\"M0 0\"></path></a><use href=\"#a\"></use></svg><input value=1><button>Allow</button>").unwrap();
        assert_eq!(shown.links, ["https://x.example/"], "only the link in the drawing has an address that may be opened");
        assert_eq!(shown.html.matches("href").count(), 1, "{}", shown.html);
        for gone in ["passwd", "/local", "ping", "target", "<use", "<input", "<button", "x.example"] {
            assert!(!shown.html.contains(gone), "{gone}: {}", shown.html);
        }
        assert!(shown.html.contains("viewBox") && shown.html.contains("<path"), "{}", shown.html);
    }

    #[test]
    fn each_kind_exports_in_its_own_formats() {
        assert!(export(Kind::Document, "t", "# Hi", "docx").unwrap().starts_with(b"PK"));
        assert!(export(Kind::Document, "t", "# Hi", "pdf").unwrap().starts_with(b"%PDF"));
        assert_eq!(export(Kind::Document, "t", "# Hi", "md").unwrap(), b"# Hi");
        assert!(String::from_utf8(export(Kind::Page, "t", "<p>x</p>", "html").unwrap()).unwrap().contains(PAGE_POLICY));
        assert!(export(Kind::Page, "t", "<p>x</p>", "csv").is_err() && export(Kind::Tracker, "t", TRACKER, "docx").is_err());
    }

    #[test]
    fn old_versions_are_dropped_and_deleting_takes_them_all() {
        let s = Store::in_memory().unwrap();
        let d = |text: &'static str| Draft { title: "t", content: text, preview: text, outside: false, secret: false, by_owner: false, run_id: "" };
        let id = s.create_artifact("document", "s", None, &d("one")).unwrap();
        s.update_artifact(id, 1, &Draft { by_owner: true, ..d("the owner's") }).unwrap();
        for v in 2..KEEP_VERSIONS + 10 {
            s.update_artifact(id, v, &d("more")).unwrap();
        }
        let kept = s.artifact_versions(id).unwrap();
        assert_eq!((kept.len() as i64, kept.iter().filter(|v| v.by_owner).count()), (KEEP_VERSIONS + 1, 1), "a bot's versions never push out the owner's");
        assert_eq!(s.artifact_content(id, Some(2)).unwrap().unwrap().1, "the owner's");
        // One run's versions, and the owner's of one sitting, are one version each.
        let last = s.artifact(id).unwrap().unwrap().version;
        for v in last..last + 4 {
            s.update_artifact(id, v, &Draft { run_id: "r", ..d("run") }).unwrap();
        }
        for v in last + 4..last + 8 {
            s.update_artifact(id, v, &Draft { by_owner: true, ..d("tick") }).unwrap();
        }
        assert_eq!(s.artifact_versions(id).unwrap().iter().take(3).map(|v| v.version).collect::<Vec<_>>(), [last + 8, last + 4, last]);
        // Putting one back keeps the edit before it, and a later edit keeps the one put back.
        restore(&s, id, last + 8, last + 4).unwrap().unwrap();
        s.update_artifact(id, last + 9, &Draft { by_owner: true, ..d("after") }).unwrap();
        assert_eq!(s.artifact_versions(id).unwrap().iter().take(4).map(|v| v.version).collect::<Vec<_>>(), [last + 10, last + 9, last + 8, last + 4]);
        for _ in 0..crate::store::artifacts::MAX_PER_RUN {
            s.create_artifact("document", "s", None, &Draft { run_id: "busy", ..d("x") }).unwrap();
        }
        assert!(s.create_artifact("document", "s", None, &Draft { run_id: "busy", ..d("x") }).is_err());
        assert!(s.pin_artifact(id, true).unwrap() && s.artifact(id).unwrap().unwrap().pinned);
        assert!(s.delete_artifact(id).unwrap() && !s.delete_artifact(id).unwrap());
        assert!(s.artifact_versions(id).unwrap().is_empty() && s.artifact_content(id, None).unwrap().is_none());
        assert_ne!(s.create_artifact("document", "s", None, &d("two")).unwrap(), id, "a deleted number is not used again");
    }
}

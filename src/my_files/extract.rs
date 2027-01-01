//! The text of a document, in blocks that know where they stand in it.
//!
//! PDFs and Office files come from anywhere, and their parsers are large. They run in a process of
//! their own ([`read_apart`]) that is given the bytes on stdin and has limits on its time and its
//! memory, so a file that hangs, crashes or grows without end costs that file only.

use serde::{Deserialize, Serialize};
use std::io::{Cursor, Read, Write};
use std::time::Duration;

/// Raise this when a change here gives better text, so files already read are read again.
pub const VERSION: i64 = 3;

/// The hidden command that runs [`child_main`].
pub const CHILD_COMMAND: &str = "read-document";
/// What it is given instead of an extension for [`pdf_lines`].
const PDF_LINES: &str = "pdf-lines";

/// The largest text file, and the largest PDF or Office file, in bytes.
pub const MAX_TEXT_BYTES: u64 = 5_000_000;
pub const MAX_DOCUMENT_BYTES: u64 = 40_000_000;
/// The most text kept from one file, in characters.
const MAX_CHARS: usize = 3_000_000;
/// The most of a heading kept on a block, in bytes. A longer one is cut on a character boundary.
const MAX_HEADING: usize = 256;
/// The most an Office file may unpack to. A small file can hold gigabytes of zeros.
const MAX_UNPACKED: u64 = 300_000_000;
/// The most memory the reading process may use, in bytes.
pub const CHILD_MEMORY: usize = 1_000_000_000;
/// The most the reading process may answer with, in bytes.
const CHILD_OUTPUT: usize = MAX_CHARS * 8;
const CHILD_LIMIT: Duration = Duration::from_secs(60);

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Text,
    Markdown,
    Csv,
    Html,
    Pdf,
    Word,
    OpenText,
    Slides,
    Sheet,
}

const KINDS: &[(&str, Kind)] = &[
    ("txt", Kind::Text),
    ("text", Kind::Text),
    ("org", Kind::Text),
    ("rst", Kind::Text),
    ("tex", Kind::Text),
    ("md", Kind::Markdown),
    ("markdown", Kind::Markdown),
    ("csv", Kind::Csv),
    ("tsv", Kind::Csv),
    ("html", Kind::Html),
    ("htm", Kind::Html),
    ("pdf", Kind::Pdf),
    ("docx", Kind::Word),
    ("odt", Kind::OpenText),
    ("pptx", Kind::Slides),
    ("xlsx", Kind::Sheet),
    ("xls", Kind::Sheet),
    ("ods", Kind::Sheet),
];

/// Documents Heron cannot read yet. They are named on the screen, so nobody waits for an answer
/// from one.
const UNREADABLE: &[&str] = &["pages", "numbers", "key", "doc", "ppt", "rtf", "rtfd", "epub", "odp"];

impl Kind {
    pub fn of(ext: &str) -> Option<Kind> {
        KINDS.iter().find(|(e, _)| *e == ext).map(|(_, k)| *k)
    }

    pub fn is_unreadable(ext: &str) -> bool {
        UNREADABLE.contains(&ext)
    }

    /// Whether the file is only text, which needs no parser.
    pub fn is_plain(self) -> bool {
        matches!(self, Kind::Text | Kind::Markdown | Kind::Csv)
    }

    pub fn max_bytes(self) -> u64 {
        if self.is_plain() || self == Kind::Html { MAX_TEXT_BYTES } else { MAX_DOCUMENT_BYTES }
    }
}

/// Where a block stands in its file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum At {
    Line(usize),
    Page(usize),
    Slide(usize),
    Row(String, usize),
    /// The format has no numbers a person could look up. The heading says where it is.
    Nowhere,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Block {
    pub at: At,
    /// The heading it stands under. For a table, its first row.
    pub heading: String,
    pub text: String,
}

/// What was read of a file.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct Document {
    pub blocks: Vec<Block>,
    /// The file goes on after the last block: it is too long to read whole.
    pub cut: bool,
}

impl std::ops::Deref for Document {
    type Target = [Block];
    fn deref(&self) -> &[Block] {
        &self.blocks
    }
}

/// Why a file has no text. The words are shown to the owner.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum Unread {
    Locked,
    NoText,
    Damaged,
    /// The reading process did not finish. The computer may have been busy, so it is tried again.
    TooSlow,
}

pub const TOO_SLOW: &str = "It took too long to open";

impl Unread {
    pub fn words(self) -> &'static str {
        match self {
            Unread::Locked => "It is locked with a password",
            Unread::NoText => "It has no text to read, such as a scan or a picture",
            Unread::Damaged => "Heron couldn't open it",
            Unread::TooSlow => TOO_SLOW,
        }
    }
}

type Read1 = Result<Document, Unread>;

/// Read a file's bytes in this process.
pub fn read(kind: Kind, bytes: &[u8]) -> Read1 {
    let blocks = match kind {
        Kind::Text => lines(&decode(bytes)?, false),
        Kind::Markdown => lines(&decode(bytes)?, true),
        Kind::Csv => csv(&decode(bytes)?),
        Kind::Html => html(bytes)?,
        Kind::Pdf => pdf(bytes)?,
        Kind::Word => word(bytes)?,
        Kind::OpenText => open_text(bytes)?,
        Kind::Slides => slides(bytes)?,
        Kind::Sheet => sheet(bytes)?,
    };
    let (mut room, mut cut) = (MAX_CHARS, false);
    let blocks: Vec<Block> = blocks
        .into_iter()
        .filter(|b| !b.text.trim().is_empty())
        .take_while(|b| {
            let fits = room > 0;
            cut |= !fits;
            // Headings are copied onto every block, so they count toward the same budget as the text.
            room = room.saturating_sub(b.text.len() + b.heading.len());
            fits
        })
        .collect();
    if blocks.iter().map(|b| b.text.chars().filter(|c| c.is_alphanumeric()).count()).sum::<usize>() < 3 {
        return Err(Unread::NoText);
    }
    Ok(Document { blocks, cut })
}

/// Read a file's bytes in a process of its own, unless it is plain text.
pub fn read_apart(kind: Kind, ext: &str, bytes: Vec<u8>) -> Read1 {
    if kind.is_plain() {
        return read(kind, &bytes);
    }
    #[cfg(test)]
    if FAKE_SLOW.get() {
        return Err(Unread::TooSlow);
    }
    // A test program is not Heron and has no such command.
    if cfg!(test) {
        return std::panic::catch_unwind(|| read(kind, &bytes)).unwrap_or(Err(Unread::Damaged));
    }
    child(ext, bytes).unwrap_or(Err(Unread::Damaged))
}

/// The lines of a PDF as they stand on its pages, opened with the password its owner gave. Read in a
/// process of its own, which gets the password on stdin and never as an argument others could list.
pub fn pdf_lines(bytes: Vec<u8>, password: &str) -> Result<Vec<String>, Unread> {
    if cfg!(test) {
        return std::panic::catch_unwind(|| read_pdf_lines(&bytes, password)).unwrap_or(Err(Unread::Damaged));
    }
    let mut input = (password.len() as u32).to_le_bytes().to_vec();
    input.extend_from_slice(password.as_bytes());
    input.extend(bytes);
    child(PDF_LINES, input).unwrap_or(Err(Unread::Damaged))
}

fn read_pdf_lines(bytes: &[u8], password: &str) -> Result<Vec<String>, Unread> {
    let mut room = MAX_CHARS;
    let mut out = vec![];
    for (_, text) in pdf_pages(bytes, password)? {
        // A statement without one of its pages would be wrong, and not look it.
        let text = text.ok_or(Unread::Damaged)?;
        for line in text.lines().map(|l| l.split_whitespace().collect::<Vec<_>>().join(" ")).filter(|l| !l.is_empty()) {
            // Half a statement would show half the money.
            room = room.checked_sub(line.len()).ok_or(Unread::TooSlow)?;
            out.push(line);
        }
    }
    if out.is_empty() { Err(Unread::NoText) } else { Ok(out) }
}

/// A text file's characters, whatever it was saved as.
pub fn text(bytes: &[u8]) -> Result<String, Unread> {
    decode(bytes)
}

#[cfg(test)]
thread_local! {
    /// The reading process does not finish in time.
    pub(super) static FAKE_SLOW: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}

fn child<T: serde::de::DeserializeOwned>(ext: &str, bytes: Vec<u8>) -> Option<Result<T, Unread>> {
    use std::process::{Command, Stdio};
    let mut child = Command::new(std::env::current_exe().ok()?)
        .args([CHILD_COMMAND, ext])
        .env_clear()
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .ok()?;
    let mut input = child.stdin.take()?;
    let mut output = child.stdout.take()?;
    // Both pipes are served at once: the child may fill one while the other still waits.
    let writer = std::thread::spawn(move || {
        let _ = input.write_all(&bytes);
    });
    let (done, answer) = std::sync::mpsc::channel();
    let reader = std::thread::spawn(move || {
        let mut out = vec![];
        let _ = output.by_ref().take(CHILD_OUTPUT as u64).read_to_end(&mut out);
        let _ = done.send(out);
    });
    let out = answer.recv_timeout(CHILD_LIMIT);
    // Finished or not, nothing more is wanted from it. Killing it also ends the two threads.
    let _ = child.kill();
    let _ = child.wait();
    let _ = writer.join();
    let _ = reader.join();
    match out {
        Ok(out) => serde_json::from_slice(&out).ok(),
        Err(_) => Some(Err(Unread::TooSlow)),
    }
}

/// `heron read-document <extension>`: the document on stdin, its blocks as JSON on stdout. It reads
/// no settings and opens no file.
pub fn child_main(ext: &str) -> anyhow::Result<()> {
    if ext == PDF_LINES {
        let mut all = vec![];
        std::io::stdin().take(MAX_DOCUMENT_BYTES + 1).read_to_end(&mut all)?;
        let (length, rest) = all.split_first_chunk::<4>().ok_or_else(|| anyhow::anyhow!("no document"))?;
        let (password, bytes) = rest.split_at_checked(u32::from_le_bytes(*length) as usize).ok_or_else(|| anyhow::anyhow!("no document"))?;
        let lines = read_pdf_lines(bytes, std::str::from_utf8(password)?);
        std::io::stdout().write_all(&serde_json::to_vec(&lines)?)?;
        return Ok(());
    }
    let kind = Kind::of(ext).ok_or_else(|| anyhow::anyhow!("unknown kind of document"))?;
    let mut bytes = vec![];
    std::io::stdin().take(MAX_DOCUMENT_BYTES + 1).read_to_end(&mut bytes)?;
    let out = answer(read(kind, &bytes))?;
    std::io::stdout().write_all(&out)?;
    Ok(())
}

/// The answer of the reading process. Many short lines take more room there than in the file, so what
/// does not fit is left off and the document says it is cut.
fn answer(mut read: Read1) -> serde_json::Result<Vec<u8>> {
    loop {
        let out = serde_json::to_vec(&read)?;
        match &mut read {
            Ok(document) if out.len() > CHILD_OUTPUT => {
                document.blocks.truncate((document.blocks.len() as u64 * CHILD_OUTPUT as u64 / out.len() as u64 * 9 / 10) as usize);
                document.cut = true;
            }
            _ => return Ok(out),
        }
    }
}

fn decode(bytes: &[u8]) -> Result<String, Unread> {
    let text = match bytes {
        [0xff, 0xfe, rest @ ..] => utf16(rest, u16::from_le_bytes),
        [0xfe, 0xff, rest @ ..] => utf16(rest, u16::from_be_bytes),
        // Not one character outside ASCII reads as UTF-8: an older file in Latin-1, as Windows writes it.
        _ if std::str::from_utf8(bytes).is_err() && bytes.utf8_chunks().all(|c| c.valid().is_ascii()) => bytes.iter().map(|b| windows_1252(*b)).collect(),
        _ => String::from_utf8_lossy(bytes).into_owned(),
    };
    // A binary file with a text name.
    if text.contains('\0') {
        return Err(Unread::Damaged);
    }
    Ok(text.trim_start_matches('\u{feff}').to_string())
}

/// Latin-1, with the signs Windows puts where it has none.
fn windows_1252(byte: u8) -> char {
    match byte {
        0x80..=0x9f => "€\u{81}‚ƒ„…†‡ˆ‰Š‹Œ\u{8d}Ž\u{8f}\u{90}‘’“”•–—˜™š›œ\u{9d}žŸ".chars().nth(usize::from(byte - 0x80)).unwrap_or('\u{fffd}'),
        _ => char::from(byte),
    }
}

fn utf16(bytes: &[u8], unit: fn([u8; 2]) -> u16) -> String {
    let units: Vec<u16> = bytes.as_chunks::<2>().0.iter().map(|c| unit(*c)).collect();
    String::from_utf16_lossy(&units)
}

fn lines(text: &str, markdown: bool) -> Vec<Block> {
    let mut heading = String::new();
    let mut fenced = false;
    let mut room = MAX_CHARS;
    let mut out = vec![];
    for (i, line) in text.lines().enumerate() {
        if markdown {
            fenced ^= line.trim_start().starts_with("```");
            if let Some(title) = heading_of(line).filter(|_| !fenced) {
                heading = title;
            }
        }
        let body = line.trim_end().to_string();
        let kept = !body.trim().is_empty();
        // Stop once the budget is gone, so a long heading is not copied onto every later line. The
        // one line more tells `read` that the text went on.
        if kept && room == 0 {
            out.push(Block { at: At::Line(i + 1), heading: String::new(), text: body });
            break;
        }
        if kept {
            room = room.saturating_sub(body.len() + heading.len());
        }
        out.push(Block { at: At::Line(i + 1), heading: heading.clone(), text: body });
    }
    out
}

/// The words of a Markdown heading line, shortened when they are very long.
fn heading_of(line: &str) -> Option<String> {
    let rest = line.trim_start_matches('#');
    let level = line.len() - rest.len();
    ((1..=6).contains(&level) && rest.starts_with(' '))
        .then(|| clip_heading(rest.trim().trim_end_matches('#').trim()))
        .filter(|t| !t.is_empty())
}

/// Keep the start of `title`, at most [`MAX_HEADING`] bytes, on a character boundary.
fn clip_heading(title: &str) -> String {
    if title.len() <= MAX_HEADING {
        return title.to_string();
    }
    let mut end = MAX_HEADING;
    while end > 0 && !title.is_char_boundary(end) {
        end -= 1;
    }
    title[..end].to_string()
}

fn csv(text: &str) -> Vec<Block> {
    table("", text.lines().enumerate().map(|(i, l)| (i + 1, l.trim().to_string())))
}

/// Rows of a table. Each carries the first row, so a passage from the middle still says what its
/// columns are.
fn table(sheet: &str, rows: impl Iterator<Item = (usize, String)>) -> Vec<Block> {
    let mut head = String::new();
    let mut out = vec![];
    for (n, text) in rows.filter(|(_, t)| !t.trim().is_empty()) {
        if head.is_empty() {
            head = crate::util::preview(&text, 400);
        }
        out.push(Block { at: At::Row(sheet.to_string(), n), heading: head.clone(), text });
    }
    out
}

fn html(bytes: &[u8]) -> Result<Vec<Block>, Unread> {
    let text = html2text::from_read(bytes, 10_000).map_err(|_| Unread::Damaged)?;
    let mut blocks = lines(&text, true);
    // Lines of the text made from a page are not lines of the page.
    blocks.iter_mut().for_each(|b| b.at = At::Nowhere);
    Ok(blocks)
}

fn pdf(bytes: &[u8]) -> Result<Vec<Block>, Unread> {
    let pages = pdf_pages(bytes, "")?;
    Ok(pages.into_iter().filter_map(|(number, text)| Some((number, text?))).flat_map(|(number, text)| paragraphs(&text).into_iter().map(move |text| Block { at: At::Page(number), heading: String::new(), text })).collect())
}

/// The text of each page, None for one that can't be read. Many files are encrypted with an empty password, only to carry printing rules.
fn pdf_pages(bytes: &[u8], password: &str) -> Result<Vec<(usize, Option<String>)>, Unread> {
    use pdf_extract::{output_doc_page, Document, LoadOptions, PlainTextOutput};
    let mut doc = Document::load_mem(bytes).map_err(|_| Unread::Damaged)?;
    if doc.is_encrypted() && doc.decrypt("").is_err() {
        // A file that needs a password is read whole only when it is opened with it from the start.
        doc = Some(password).filter(|p| !p.is_empty()).and_then(|p| Document::load_mem_with_options(bytes, LoadOptions::with_password(p)).ok()).ok_or(Unread::Locked)?;
    }
    let mut out = vec![];
    for number in doc.get_pages().into_keys() {
        // One page the parser cannot take does not cost the others.
        let page = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            let mut text = String::new();
            output_doc_page(&doc, &mut PlainTextOutput::new(&mut text), number).ok().map(|()| text)
        }));
        out.push((number as usize, page.ok().flatten()));
    }
    Ok(out)
}

/// Text laid out in short lines, as paragraphs.
fn paragraphs(text: &str) -> Vec<String> {
    let mut out: Vec<String> = vec![];
    let mut now = String::new();
    for line in text.lines().map(str::trim).chain([""]) {
        if line.is_empty() {
            if !now.is_empty() {
                out.push(std::mem::take(&mut now));
            }
            continue;
        }
        if !now.is_empty() {
            now.push(' ');
        }
        now.extend(line.split_whitespace().flat_map(|w| [w, " "]));
        now.truncate(now.trim_end().len());
    }
    out
}

type Zip<'a> = zip::ZipArchive<Cursor<&'a [u8]>>;

/// An Office file is a zip archive. An encrypted one is not.
fn unzip(bytes: &[u8]) -> Result<Zip<'_>, Unread> {
    if bytes.starts_with(&[0xd0, 0xcf, 0x11, 0xe0]) {
        return Err(Unread::Locked);
    }
    let mut zip = zip::ZipArchive::new(Cursor::new(bytes)).map_err(|_| Unread::Damaged)?;
    // Unpacked once to count, because the sizes a file declares can be wrong.
    let mut room = MAX_UNPACKED;
    for i in 0..zip.len() {
        let Ok(mut entry) = zip.by_index(i) else { continue };
        if entry.size() > room {
            return Err(Unread::Damaged);
        }
        // An entry that breaks off is judged by the reader that needs it.
        let mut buffer = [0u8; 64 * 1024];
        while let Ok(n @ 1..) = entry.read(&mut buffer) {
            room = room.checked_sub(n as u64).ok_or(Unread::Damaged)?;
        }
    }
    Ok(zip)
}

fn part(zip: &mut Zip, name: &str) -> Option<String> {
    let mut text = String::new();
    zip.by_name(name).ok()?.take(MAX_UNPACKED).read_to_string(&mut text).ok()?;
    Some(text)
}

/// One paragraph of an XML document: its style, and its text.
struct Paragraph {
    style: String,
    text: String,
}

/// The names one format uses.
struct Names {
    paragraph: &'static [&'static str],
    /// Text counts only inside this element. Empty: anywhere in a paragraph.
    run: &'static str,
    cell: &'static str,
    row: &'static str,
    /// The element and attribute that name a paragraph's style.
    style: (&'static str, &'static str),
    /// What stands in the file but not on the page, such as text that was deleted with changes tracked.
    skip: &'static [&'static str],
}

fn xml(text: &str, names: &Names) -> Result<Vec<Paragraph>, Unread> {
    use quick_xml::events::Event;
    let mut reader = quick_xml::Reader::from_str(text);
    let mut out = vec![];
    let (mut style, mut now) = (String::new(), String::new());
    let (mut depth, mut runs, mut skipped, mut cells) = (0usize, 0usize, 0usize, 0usize);
    let attribute = |e: &quick_xml::events::BytesStart, name: &str| e.attributes().flatten().find(|a| a.key.as_ref() == name).map(|a| a.value.to_string());
    let mut flush = |style: &mut String, now: &mut String| {
        let text = std::mem::take(now);
        out.push(Paragraph { style: std::mem::take(style), text: text.split_whitespace().collect::<Vec<_>>().join(" ") });
    };
    loop {
        let event = reader.read_event().map_err(|_| Unread::Damaged)?;
        match &event {
            Event::Eof => break,
            Event::Start(e) | Event::Empty(e) => {
                let opens = matches!(event, Event::Start(_));
                let name = e.name();
                let name = name.as_ref();
                if opens && (skipped > 0 || names.skip.contains(&name)) {
                    skipped += 1;
                    continue;
                }
                if name == names.style.0 {
                    if let Some(found) = attribute(e, names.style.1) {
                        style = found;
                    }
                }
                if matches!(name, "w:tab" | "w:br" | "a:br" | "text:tab" | "text:line-break" | "text:s") {
                    now.push(' ');
                }
                if opens {
                    depth += names.paragraph.contains(&name) as usize;
                    runs += (name == names.run) as usize;
                    cells += (name == names.cell) as usize;
                }
            }
            Event::End(e) => {
                let name = e.name();
                let name = name.as_ref();
                if skipped > 0 {
                    skipped -= 1;
                    continue;
                }
                runs -= (name == names.run && runs > 0) as usize;
                if names.paragraph.contains(&name) {
                    depth = depth.saturating_sub(1);
                    // The cells of a row stay on one line.
                    if cells == 0 { flush(&mut style, &mut now) } else { now.push(' ') }
                }
                if name == names.cell {
                    cells = cells.saturating_sub(1);
                    now.push_str("| ");
                }
                if name == names.row && cells == 0 {
                    flush(&mut style, &mut now);
                }
            }
            Event::Text(t) if skipped == 0 && depth > 0 && (names.run.is_empty() || runs > 0) => now.push_str(&t.xml10_content()),
            Event::CData(t) if skipped == 0 && depth > 0 && (names.run.is_empty() || runs > 0) => now.push_str(&t.xml10_content()),
            Event::GeneralRef(r) if skipped == 0 && depth > 0 && (names.run.is_empty() || runs > 0) => {
                let name = r.xml10_content();
                match r.resolve_char_ref() {
                    Ok(Some(c)) => now.push(c),
                    _ => now.push_str(quick_xml::escape::resolve_predefined_entity(&name).unwrap_or(" ")),
                }
            }
            _ => {}
        }
    }
    flush(&mut style, &mut now);
    Ok(out)
}

/// Paragraphs under the heading they follow.
fn under_headings(paragraphs: Vec<Paragraph>, is_heading: impl Fn(&str) -> bool) -> Vec<Block> {
    let mut heading = String::new();
    paragraphs
        .into_iter()
        .filter(|p| !p.text.is_empty())
        .map(|p| {
            if is_heading(&p.style) {
                heading = crate::util::preview(&p.text, 160);
            }
            Block { at: At::Nowhere, heading: heading.clone(), text: p.text }
        })
        .collect()
}

const WORD: Names = Names {
    paragraph: &["w:p"],
    run: "w:t",
    cell: "w:tc",
    row: "w:tr",
    style: ("w:pStyle", "w:val"),
    // A drawing is stored twice, the second time for old programs.
    skip: &["w:del", "w:moveFrom", "mc:Fallback"],
};

fn word(bytes: &[u8]) -> Result<Vec<Block>, Unread> {
    let mut zip = unzip(bytes)?;
    let body = part(&mut zip, "word/document.xml").ok_or(Unread::Damaged)?;
    let mut blocks = under_headings(xml(&body, &WORD)?, |s| s.to_ascii_lowercase().starts_with("heading") || s == "Title");
    for (name, heading) in [("word/footnotes.xml", "Footnotes"), ("word/endnotes.xml", "Endnotes")] {
        if let Some(notes) = part(&mut zip, name) {
            blocks.extend(xml(&notes, &WORD)?.into_iter().filter(|p| !p.text.is_empty()).map(|p| Block { at: At::Nowhere, heading: heading.into(), text: p.text }));
        }
    }
    Ok(blocks)
}

fn open_text(bytes: &[u8]) -> Result<Vec<Block>, Unread> {
    let mut zip = unzip(bytes)?;
    let body = part(&mut zip, "content.xml").ok_or(Unread::Damaged)?;
    let names = Names {
        paragraph: &["text:p", "text:h"],
        run: "",
        cell: "table:table-cell",
        row: "table:table-row",
        style: ("text:h", "text:outline-level"),
        skip: &["text:tracked-changes", "office:annotation"],
    };
    // The outline level is a number, and only a heading has one.
    Ok(under_headings(xml(&body, &names)?, |s| !s.is_empty()))
}

fn slides(bytes: &[u8]) -> Result<Vec<Block>, Unread> {
    let mut zip = unzip(bytes)?;
    let mut numbers: Vec<usize> = zip.file_names().filter_map(|n| n.ok()?.strip_prefix("ppt/slides/slide")?.strip_suffix(".xml")?.parse().ok()).collect();
    numbers.sort_unstable();
    let order = slide_order(&mut zip).filter(|o| o.len() == numbers.len()).unwrap_or(numbers);
    let names = Names { paragraph: &["a:p"], run: "a:t", cell: "a:tc", row: "a:tr", style: ("", ""), skip: &["mc:Fallback"] };
    let mut out = vec![];
    for (i, number) in order.into_iter().enumerate() {
        let Some(body) = part(&mut zip, &format!("ppt/slides/slide{number}.xml")) else { continue };
        let lines: Vec<String> = xml(&body, &names)?.into_iter().map(|p| p.text).filter(|t| !t.is_empty()).collect();
        let heading = lines.first().map(|l| crate::util::preview(l, 160)).unwrap_or_default();
        out.extend(lines.into_iter().map(|text| Block { at: At::Slide(i + 1), heading: heading.clone(), text }));
    }
    Ok(out)
}

/// The slides' file numbers in the order they are shown. Moving a slide does not rename its file.
fn slide_order(zip: &mut Zip) -> Option<Vec<usize>> {
    use quick_xml::events::Event;
    let elements = |text: &str, element: &str, keys: [&str; 2]| -> Vec<[String; 2]> {
        let mut reader = quick_xml::Reader::from_str(text);
        let mut out = vec![];
        while let Ok(event) = reader.read_event() {
            match event {
                Event::Eof => break,
                Event::Start(e) | Event::Empty(e) if e.name().as_ref() == element => {
                    out.push(keys.map(|k| e.attributes().flatten().find(|a| a.key.as_ref() == k).map(|a| a.value.to_string()).unwrap_or_default()));
                }
                _ => {}
            }
        }
        out
    };
    let files = elements(&part(zip, "ppt/_rels/presentation.xml.rels")?, "Relationship", ["Id", "Target"]);
    elements(&part(zip, "ppt/presentation.xml")?, "p:sldId", ["r:id", "id"])
        .into_iter()
        .map(|[id, _]| files.iter().find(|f| f[0] == id)?[1].rsplit('/').next()?.strip_prefix("slide")?.strip_suffix(".xml")?.parse().ok())
        .collect()
}

fn sheet(bytes: &[u8]) -> Result<Vec<Block>, Unread> {
    use calamine::{Data, Reader};
    // An `.xls` file starts like an encrypted one, so only a zip is checked here.
    if bytes.starts_with(b"PK") {
        unzip(bytes)?;
    }
    let mut book = calamine::open_workbook_auto_from_rs(Cursor::new(bytes)).map_err(|e| if e.to_string().to_lowercase().contains("password") { Unread::Locked } else { Unread::Damaged })?;
    let mut out = vec![];
    for name in book.sheet_names() {
        let Ok(range) = book.worksheet_range(&name) else { continue };
        let first = range.start().map_or(0, |(row, _)| row as usize);
        let cell = |c: &Data| match c {
            Data::DateTime(d) if d.is_datetime() => {
                let (y, mo, day, h, mi, ..) = d.to_ymd_hms_milli();
                if (h, mi) == (0, 0) { format!("{y:04}-{mo:02}-{day:02}") } else { format!("{y:04}-{mo:02}-{day:02} {h:02}:{mi:02}") }
            }
            // A sum such as 0.1 + 0.2 is shown as a person would write it.
            Data::Float(f) => format!("{}", (f * 1e6).round() / 1e6),
            Data::Error(_) => String::new(),
            other => other.to_string().split_whitespace().collect::<Vec<_>>().join(" "),
        };
        let rows = range.rows().enumerate().map(|(i, row)| {
            let cells: Vec<String> = row.iter().map(cell).collect();
            let used = cells.iter().rposition(|c| !c.is_empty()).map_or(0, |last| last + 1);
            (first + i + 1, cells[..used].join(" | "))
        });
        out.extend(table(&name, rows));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    #[test]
    fn a_text_saved_as_latin_1_keeps_its_umlauts() {
        let read = |bytes: &[u8]| super::decode(bytes).ok().unwrap();
        assert_eq!(read(b"Gr\xfc\xdfe aus K\xf6ln \x96 5 \x80"), "Grüße aus Köln – 5 €");
        assert_eq!(read("Grüße".as_bytes()), "Grüße");
        // UTF-8 with one broken byte stays UTF-8.
        assert_eq!(read(b"Gr\xc3\xbc\xc3\x9fe \xff"), "Grüße \u{fffd}");
    }

    use super::*;

    #[test]
    fn a_long_markdown_heading_keeps_extraction_bounded() {
        let title = format!("{}é{}", "H".repeat(255), "H".repeat(8_000));
        let mut doc = format!("# {title}\n");
        // Short lines: without counting headings, cloned copies would pass the output budget.
        for _ in 0..20_000 {
            doc.push_str("word\n");
        }
        let blocks = read(Kind::Markdown, doc.as_bytes()).expect("a long heading still reads");
        assert!(!blocks.is_empty());
        assert!(blocks.iter().all(|b| b.heading.len() <= MAX_HEADING), "a heading stays within {MAX_HEADING} bytes");
        assert!(blocks.iter().all(|b| title.starts_with(&b.heading)), "a shortened heading is a prefix of the original");
        // 255 ASCII letters fill 255 bytes; the next letter is two bytes, so the cut stops before it.
        assert_eq!(blocks[0].heading, "H".repeat(255));
        let total: usize = blocks.iter().map(|b| b.heading.len() + b.text.len()).sum();
        // The last kept block may pass the budget, as before.
        assert!(total <= MAX_CHARS + MAX_HEADING + "word".len(), "{total}");
    }
}

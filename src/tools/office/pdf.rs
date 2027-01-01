//! A small PDF writer for documents made from Markdown: A4 pages, the standard Helvetica and
//! Courier fonts (nothing embedded), word wrapping and page breaks. Pure Rust, no dependencies.
//! The standard fonts only carry the letters of Windows-1252, so a text that needs others is refused.

use super::markdown::{Block, Span};

const PAGE_W: f64 = 595.0;
const PAGE_H: f64 = 842.0;
const MARGIN: f64 = 56.0;
const BODY: f64 = 11.0;

/// Helvetica advance widths (per 1000 units) for ASCII 32..=126, from the standard AFM metrics.
const HELVETICA: [u16; 95] = [
    278, 278, 355, 556, 556, 889, 667, 191, 333, 333, 389, 584, 278, 333, 278, 278, 556, 556, 556, 556, 556, 556, 556, 556, 556, 556, 278, 278, 584, 584, 584, 556, 1015, 667, 667, 722, 722, 667, 611, 778, 722, 278, 500, 667, 556, 833, 722, 778, 667, 778, 722, 667, 611, 722, 667, 944, 667, 667, 611, 278, 278, 278, 469, 556, 333, 556, 556, 500, 556, 556, 278, 556, 556, 222, 222, 500, 222, 833, 556, 556, 556, 556, 333, 500, 278, 556, 500, 722, 500, 500, 500, 334, 260, 334, 584,
];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Font {
    Regular,
    Bold,
    Italic,
    Mono,
}

impl Font {
    fn name(self) -> &'static str {
        match self {
            Font::Regular => "F1",
            Font::Bold => "F2",
            Font::Italic => "F3",
            Font::Mono => "F4",
        }
    }

    fn of(span: &Span) -> Font {
        if span.code {
            Font::Mono
        } else if span.bold {
            Font::Bold
        } else if span.italic {
            Font::Italic
        } else {
            Font::Regular
        }
    }

    fn width(self, text: &str, size: f64) -> f64 {
        let units: f64 = text
            .chars()
            .map(|c| match self {
                Font::Mono => 600.0,
                _ => {
                    let w = (c as u32).checked_sub(32).and_then(|i| HELVETICA.get(i as usize)).copied().unwrap_or(556) as f64;
                    if self == Font::Bold { w * 1.06 } else { w }
                }
            })
            .sum();
        units * size / 1000.0
    }
}

/// Where Windows-1252 puts the characters that are not at their own place in it.
const WIN_ANSI: &str = "€\u{81}‚ƒ„…†‡ˆ‰Š‹Œ\u{8d}Ž\u{8f}\u{90}‘’“”•–—˜™š›œ\u{9d}žŸ";

/// The character's byte in WinAnsiEncoding, if it has one.
fn win_ansi(c: char) -> Option<u8> {
    match c {
        ' '..='~' | '\u{a0}'..='\u{ff}' => Some(c as u32 as u8),
        '\t' => Some(b' '),
        _ if c.is_control() => None,
        _ => WIN_ANSI.chars().position(|w| w == c).map(|i| 0x80 + i as u8),
    }
}

/// Common signs the fonts lack, as people type them without.
pub fn plain(text: &str) -> std::borrow::Cow<'_, str> {
    let written = |c| {
        Some(match c {
            '→' | '⇒' | '➜' => "->",
            '←' => "<-",
            '≥' => ">=",
            '≤' => "<=",
            '≠' => "!=",
            '≈' => "~",
            '−' | '‑' | '‐' => "-",
            '✓' | '✔' | '✅' => "[x]",
            '☐' => "[ ]",
            '\u{2002}'..='\u{200a}' | '\u{202f}' => " ",
            '\u{200b}'..='\u{200d}' | '\u{2060}' | '\u{fe0e}' | '\u{fe0f}' | '\u{feff}' => "",
            _ => return None,
        })
    };
    if !text.chars().any(|c| written(c).is_some()) {
        return text.into();
    }
    text.chars().map(|c| written(c).map_or_else(|| c.to_string(), str::to_string)).collect::<String>().into()
}

/// The characters of `text`, as [`plain`] gives it, that a PDF from here can't show, each once.
pub fn missing(text: &str) -> String {
    let mut out = String::new();
    for c in text.chars() {
        if !c.is_control() && win_ansi(c).is_none() && !out.contains(c) {
            out.push(c);
        }
    }
    out
}

/// Text as a PDF string literal in WinAnsiEncoding.
fn literal(text: &str) -> String {
    let mut out = String::from("(");
    for c in text.chars() {
        if matches!(c, '(' | ')' | '\\') {
            out.push('\\');
        }
        let byte = win_ansi(c).unwrap_or(b'?');
        if byte >= 0x80 {
            out.push_str(&format!("\\{byte:03o}"));
        } else {
            out.push(byte as char);
        }
    }
    out.push(')');
    out
}

struct Layout {
    pages: Vec<String>,
    page: String,
    y: f64,
}

impl Layout {
    fn new() -> Layout {
        Layout { pages: vec![], page: String::new(), y: PAGE_H - MARGIN }
    }

    fn need(&mut self, height: f64) {
        if self.y - height < MARGIN && !self.page.is_empty() {
            self.pages.push(std::mem::take(&mut self.page));
            self.y = PAGE_H - MARGIN;
        }
    }

    fn text(&mut self, x: f64, font: Font, size: f64, text: &str) {
        self.page.push_str(&format!("BT /{} {size:.1} Tf {x:.2} {:.2} Td {} Tj ET\n", font.name(), self.y, literal(text)));
    }

    /// One line of code as it is written, spaces and all, cut where the page ends. An empty one takes a line.
    fn code(&mut self, line: &str, size: f64, left: f64) {
        let leading = size * 1.35;
        let fits = ((PAGE_W - MARGIN - left) / Font::Mono.width("m", size)).floor().max(1.0) as usize;
        let chars: Vec<char> = line.trim_end().chars().collect();
        for part in if chars.is_empty() { vec![&chars[..]] } else { chars.chunks(fits).collect() } {
            self.need(leading);
            self.y -= size;
            if !part.is_empty() {
                self.text(left, Font::Mono, size, &part.iter().collect::<String>());
            }
            self.y -= leading - size;
        }
    }

    /// Wrap styled words into lines between `left` and the right margin.
    fn spans(&mut self, spans: &[Span], size: f64, left: f64, bold: bool) {
        let leading = size * 1.35;
        let max = PAGE_W - MARGIN - left;
        let mut words: Vec<(Font, bool, String)> = vec![];
        for s in spans {
            let font = if bold && !s.code { Font::Bold } else { Font::of(s) };
            for (i, part) in s.text.split(' ').enumerate() {
                if i > 0 {
                    words.push((font, s.strike, " ".into()));
                }
                if !part.is_empty() {
                    words.push((font, s.strike, part.to_string()));
                }
            }
        }
        let mut line: Vec<(Font, bool, String)> = vec![];
        let mut width = 0.0;
        let emit = |layout: &mut Layout, line: &mut Vec<(Font, bool, String)>| {
            while line.last().is_some_and(|(_, _, w)| w == " ") {
                line.pop();
            }
            if line.is_empty() {
                return;
            }
            layout.need(leading);
            layout.y -= size;
            let mut x = left;
            for (font, strike, word) in line.iter() {
                layout.text(x, *font, size, word);
                let end = x + font.width(word, size);
                if *strike {
                    let y = layout.y + size * 0.28;
                    layout.page.push_str(&format!("{x:.2} {y:.2} m {end:.2} {y:.2} l S\n"));
                }
                x = end;
            }
            layout.y -= leading - size;
            line.clear();
        };
        for (font, strike, word) in words {
            let w = font.width(&word, size);
            if word == " " && line.is_empty() {
                continue;
            }
            if width + w > max && !line.is_empty() && word != " " {
                emit(self, &mut line);
                width = 0.0;
            }
            // A single word wider than the line is cut into pieces that fit.
            if w > max {
                let mut piece = String::new();
                for c in word.chars() {
                    if font.width(&format!("{piece}{c}"), size) > max && !piece.is_empty() {
                        line.push((font, strike, std::mem::take(&mut piece)));
                        emit(self, &mut line);
                    }
                    piece.push(c);
                }
                width = font.width(&piece, size);
                line.push((font, strike, piece));
                continue;
            }
            width += w;
            line.push((font, strike, word));
        }
        emit(self, &mut line);
    }

    fn finish(mut self) -> Vec<String> {
        if !self.page.is_empty() || self.pages.is_empty() {
            self.pages.push(self.page);
        }
        self.pages
    }
}

/// The page contents for these blocks, one string of drawing operators per page.
fn lay_out(blocks: &[Block]) -> Vec<String> {
    let mut l = Layout::new();
    for block in blocks {
        match block {
            Block::Heading(level, spans) => {
                let size = match level {
                    1 => 22.0,
                    2 => 17.0,
                    3 => 14.0,
                    _ => 12.0,
                };
                l.need(size * 3.0);
                l.y -= size * 0.5;
                l.spans(spans, size, MARGIN, true);
                l.y -= 4.0;
            }
            Block::Paragraph(spans) => {
                l.spans(spans, BODY, MARGIN, false);
                l.y -= 6.0;
            }
            Block::Quote(spans) => {
                l.spans(spans, BODY, MARGIN + 18.0, false);
                l.y -= 6.0;
            }
            Block::Item { depth, number, spans } => {
                let indent = MARGIN + 14.0 + *depth as f64 * 16.0;
                let marker = number.map(|n| format!("{n}.")).unwrap_or_else(|| "\u{2022}".into());
                l.need(BODY * 1.35);
                let top = l.y;
                l.y -= BODY;
                l.text(indent - 12.0, Font::Regular, BODY, &marker);
                l.y = top;
                l.spans(spans, BODY, indent + 4.0, false);
                l.y -= 2.0;
            }
            Block::Code(text) => {
                for line in text.lines() {
                    l.code(line, 9.5, MARGIN + 8.0);
                }
                l.y -= 6.0;
            }
            Block::Rule => {
                l.need(14.0);
                l.y -= 7.0;
                l.page.push_str(&format!("0.6 G {MARGIN:.2} {:.2} m {:.2} {:.2} l S 0 G\n", l.y, PAGE_W - MARGIN, l.y));
                l.y -= 7.0;
            }
        }
    }
    l.finish()
}

/// A complete PDF file for these blocks. `title` goes in the document information.
pub fn render(blocks: &[Block], title: &str) -> Vec<u8> {
    let pages = lay_out(blocks);
    let mut objects: Vec<String> = vec![];
    // 1 catalog, 2 pages, 3-6 fonts, 7 info, then a page and its contents per page.
    let first_page = 8;
    let kids: Vec<String> = (0..pages.len()).map(|i| format!("{} 0 R", first_page + i * 2)).collect();
    objects.push("<< /Type /Catalog /Pages 2 0 R >>".into());
    objects.push(format!("<< /Type /Pages /Kids [{}] /Count {} >>", kids.join(" "), pages.len()));
    for base in ["Helvetica", "Helvetica-Bold", "Helvetica-Oblique", "Courier"] {
        objects.push(format!("<< /Type /Font /Subtype /Type1 /BaseFont /{base} /Encoding /WinAnsiEncoding >>"));
    }
    objects.push(format!("<< /Title {} /Producer (Heron) >>", literal(title)));
    for (i, content) in pages.iter().enumerate() {
        let contents = first_page + i * 2 + 1;
        objects.push(format!(
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {PAGE_W} {PAGE_H}] /Resources << /Font << /F1 3 0 R /F2 4 0 R /F3 5 0 R /F4 6 0 R >> >> /Contents {contents} 0 R >>"
        ));
        objects.push(format!("<< /Length {} >>\nstream\n{content}endstream", content.len()));
    }
    let mut out: Vec<u8> = b"%PDF-1.4\n%\xe2\xe3\xcf\xd3\n".to_vec();
    let mut offsets = vec![];
    for (i, body) in objects.iter().enumerate() {
        offsets.push(out.len());
        out.extend_from_slice(format!("{} 0 obj\n{body}\nendobj\n", i + 1).as_bytes());
    }
    let xref = out.len();
    out.extend_from_slice(format!("xref\n0 {}\n0000000000 65535 f \n", objects.len() + 1).as_bytes());
    for off in offsets {
        out.extend_from_slice(format!("{off:010} 00000 n \n").as_bytes());
    }
    out.extend_from_slice(format!("trailer\n<< /Size {} /Root 1 0 R /Info 7 0 R >>\nstartxref\n{xref}\n%%EOF\n", objects.len() + 1).as_bytes());
    out
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;
    use crate::tools::office::markdown::parse;

    /// Check a PDF's structure as a reader would: the header, `startxref` pointing at the table,
    /// every table entry pointing at its own object, and the page count. Returns the page count.
    pub(crate) fn check_pdf(bytes: &[u8]) -> usize {
        assert!(bytes.starts_with(b"%PDF-1."), "header");
        let text = String::from_utf8_lossy(bytes);
        assert!(text.trim_end().ends_with("%%EOF"));
        let start: usize = text.rsplit("startxref\n").next().unwrap().lines().next().unwrap().trim().parse().unwrap();
        assert!(bytes[start..].starts_with(b"xref\n"), "startxref points at the table");
        // Offsets count bytes: read the table from the bytes, not from the lossy text.
        let table = String::from_utf8_lossy(&bytes[start..]).into_owned();
        let count: usize = table.lines().nth(1).unwrap().split(' ').nth(1).unwrap().parse().unwrap();
        for (n, line) in table.lines().skip(3).take(count - 1).enumerate() {
            let off: usize = line[..10].parse().unwrap();
            assert!(bytes[off..].starts_with(format!("{} 0 obj", n + 1).as_bytes()), "object {} is where the table says", n + 1);
        }
        let pages = text.matches("/Type /Page ").count();
        let declared: usize = text.split("/Count ").nth(1).unwrap().split(' ').next().unwrap().parse().unwrap();
        assert_eq!(pages, declared, "the page tree counts every page");
        pages
    }

    #[test]
    fn markdown_becomes_a_valid_pdf() {
        let blocks = parse("# Report\n\nHello **world** (and) back\\slash, caf\u{e9} \u{2014} \u{20ac}5.\n\n- a\n- b\n\n1. one\n\n```\ncode\n```\n\n---\n");
        let pdf = render(&blocks, "Report");
        assert_eq!(check_pdf(&pdf), 1);
        let text = String::from_utf8_lossy(&pdf);
        assert!(text.contains("(Report) Tj"));
        assert!(text.contains("(\\(and\\)) Tj") && text.contains("(back\\\\slash,) Tj"), "parentheses and backslashes are escaped");
        assert!(text.contains("/F2 22.0 Tf"), "the heading is bold");
        assert!(text.contains("/BaseFont /Courier"));
        assert!(text.contains("(\\2005.) Tj") && text.contains("(\\227) Tj"), "the euro sign and the dash");
    }

    #[test]
    fn code_keeps_its_indentation_and_blank_lines_and_strikes_are_drawn() {
        let page = lay_out(&parse("```\ndef f():\n    return 1\n\n\treturn  2\n```\n")).remove(0);
        assert!(page.contains("(def f\\(\\):) Tj") && page.contains("(    return 1) Tj") && page.contains("(    return  2) Tj"), "{page}");
        let heights: Vec<f64> = page.lines().map(|l| l.split(' ').nth(5).unwrap().parse().unwrap()).collect();
        assert!(((heights[1] - heights[2]) - 2.0 * (heights[0] - heights[1])).abs() < 0.05, "a blank line takes a line: {heights:?}");
        let long = lay_out(&parse(&format!("```\n    {}\n```\n", "ab ".repeat(100)))).remove(0);
        assert!(long.lines().count() > 1 && long.starts_with("BT") && long.contains("(    ab ab"), "{long}");
        let page = lay_out(&parse("Pay ~~50~~ 40")).remove(0);
        assert_eq!(page.lines().filter(|l| l.ends_with(" l S")).count(), 1, "{page}");
    }

    #[test]
    fn letters_the_fonts_lack_are_written_plainly_or_named() {
        assert_eq!(plain("a \u{2192} b \u{2265} 3 \u{2714}\u{fe0f}"), "a -> b >= 3 [x]");
        assert_eq!(missing("caf\u{e9} \u{2026} \u{20ac} \u{2122} \u{17d}\n"), "");
        assert_eq!(missing("\u{4e2d}\u{6587} \u{4e2d} \u{142}"), "\u{4e2d}\u{6587}\u{142}");
    }

    #[test]
    fn long_documents_wrap_and_break_pages() {
        let para = "word ".repeat(400);
        let md = format!("# Long\n\n{para}\n\n{para}\n\n{}", "a".repeat(500));
        let pdf = render(&parse(&md), "Long");
        let pages = check_pdf(&pdf);
        assert!(pages >= 2, "{pages}");
        // No line runs past the right margin: every text position starts inside the page.
        let text = String::from_utf8_lossy(&pdf);
        for td in text.split(" Td ").filter_map(|s| s.rsplit("Tf ").next()) {
            let mut nums = td.split(' ');
            if let (Some(x), Some(y)) = (nums.next(), nums.next()) {
                if let (Ok(x), Ok(y)) = (x.parse::<f64>(), y.parse::<f64>()) {
                    assert!((0.0..PAGE_W - MARGIN).contains(&x) && y > MARGIN - 20.0, "{x} {y}");
                }
            }
        }
        assert_eq!(check_pdf(&render(&[], "Empty")), 1, "an empty document is one blank page");
    }
}

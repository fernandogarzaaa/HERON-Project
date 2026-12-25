//! Cutting a document into passages: long enough to answer from, short enough to show as a source,
//! and never across two pages, slides or sheets.

use super::extract::{At, Block};

/// A passage is closed once it is this long, in characters.
const FULL: usize = 900;
/// No passage is longer than this.
const MAX: usize = 1_500;
/// The most passages kept from one file.
pub const MAX_PASSAGES: usize = 5_000;

#[derive(Debug, Clone, PartialEq)]
pub struct Passage {
    /// Where it stands, as a person would say it: "page 3", "lines 12–30". Empty when only the
    /// heading tells.
    pub place: String,
    pub heading: String,
    pub text: String,
}

/// Whether two blocks can share a passage.
fn together(a: &Block, b: &Block) -> bool {
    a.heading == b.heading
        && match (&a.at, &b.at) {
            (At::Page(x), At::Page(y)) | (At::Slide(x), At::Slide(y)) => x == y,
            (At::Row(x, _), At::Row(y, _)) => x == y,
            (At::Line(_), At::Line(_)) | (At::Nowhere, At::Nowhere) => true,
            _ => false,
        }
}

fn span(word: &str, from: usize, to: usize) -> String {
    if from == to { format!("{word} {from}") } else { format!("{word}s {from}–{to}") }
}

fn place(first: &At, last: &At) -> String {
    match (first, last) {
        (At::Line(a), At::Line(b)) => span("line", *a, *b),
        (At::Page(n), _) => format!("page {n}"),
        (At::Slide(n), _) => format!("slide {n}"),
        (At::Row(sheet, a), At::Row(_, b)) if sheet.is_empty() => span("row", *a, *b),
        (At::Row(sheet, a), At::Row(_, b)) => format!("sheet {sheet}, {}", span("row", *a, *b)),
        _ => String::new(),
    }
}

/// Cut a text longer than [`MAX`], after a sentence where there is one.
fn pieces(text: &str) -> Vec<&str> {
    let mut out = vec![];
    let mut rest = text;
    while let Some((limit, _)) = rest.char_indices().nth(MAX) {
        let head = &rest[..limit];
        let half = head.len() / 2;
        let end = |found: Option<usize>| found.filter(|at| *at > half);
        let cut = end(head.rfind(". ").map(|i| i + 1))
            .or_else(|| end(head.rfind(['。', '！', '？']).map(|i| i + '。'.len_utf8())))
            .or_else(|| end(head.rfind(char::is_whitespace)))
            .unwrap_or(limit);
        out.push(rest[..cut].trim());
        rest = &rest[cut..];
    }
    out.push(rest.trim());
    out.retain(|p| !p.is_empty());
    out
}

pub fn cut(blocks: &[Block]) -> Vec<Passage> {
    let mut out: Vec<Passage> = vec![];
    let mut open: Vec<&Block> = vec![];
    let mut size = 0;
    for (i, block) in blocks.iter().enumerate() {
        let length = block.text.chars().count();
        let joins = open.last().is_some_and(|last| together(last, block)) && size + length <= MAX;
        // A blank line is where a full passage ends best. A long run without one is cut anyway.
        if !joins || (size >= FULL && !continues(blocks, i)) {
            close(&mut open, &mut out);
            size = 0;
        }
        size += length + 1;
        open.push(block);
        if out.len() >= MAX_PASSAGES {
            break;
        }
    }
    close(&mut open, &mut out);
    out.truncate(MAX_PASSAGES);
    out
}

/// Whether block `i` goes on with the paragraph before it: lines of text with no line missing
/// between them. Pages, slides and rows are whole paragraphs already.
fn continues(blocks: &[Block], i: usize) -> bool {
    matches!((&blocks[i - 1].at, &blocks[i].at), (At::Line(a), At::Line(b)) if a + 1 == *b)
}

fn close(open: &mut Vec<&Block>, out: &mut Vec<Passage>) {
    let (Some(first), Some(last)) = (open.first(), open.last()) else { return };
    let text = open.iter().map(|b| b.text.as_str()).collect::<Vec<_>>().join("\n");
    let place = place(&first.at, &last.at);
    for piece in pieces(&text) {
        out.push(Passage { place: place.clone(), heading: first.heading.clone(), text: piece.to_string() });
    }
    open.clear();
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::my_files::extract::{read, Kind};

    #[test]
    fn passages_keep_their_place_and_do_not_cross_a_heading() {
        let text = "# Lease\nThe flat is in Porto.\n\n## Deposit\nThe deposit is two months of rent.\nIt is paid back within 30 days.\n";
        let cut = cut(&read(Kind::Markdown, text.as_bytes()).unwrap());
        let seen: Vec<_> = cut.iter().map(|p| (p.place.as_str(), p.heading.as_str())).collect();
        assert_eq!(seen, [("lines 1–2", "Lease"), ("lines 4–6", "Deposit")]);
        assert!(cut[1].text.contains("within 30 days"));
    }

    #[test]
    fn long_text_is_cut_and_nothing_is_lost() {
        let paragraph = "The heron stood in the water and waited for a long time. ".repeat(12);
        let text = vec![paragraph.trim(); 20].join("\n\n");
        let cut = cut(&read(Kind::Text, text.as_bytes()).unwrap());
        assert!(cut.len() >= 8 && cut.iter().all(|p| p.text.chars().count() <= MAX), "{}", cut.len());
        assert_eq!(cut.iter().map(|p| p.text.matches("heron").count()).sum::<usize>(), 240);

        let one = "word ".repeat(2_000);
        let cut = super::cut(&read(Kind::Text, one.as_bytes()).unwrap());
        assert!(cut.iter().all(|p| p.place == "line 1" && p.text.chars().count() <= MAX));
        assert_eq!(cut.iter().map(|p| p.text.matches("word").count()).sum::<usize>(), 2_000);
        let no_spaces = "語".repeat(4_000);
        assert_eq!(pieces(&no_spaces).iter().map(|p| p.chars().count()).sum::<usize>(), 4_000);
    }

    #[test]
    fn rows_carry_their_columns() {
        let rows: String = (1..=200).map(|n| format!("2026-01-{n:03},Paper and ink for the office,{n}\n")).collect();
        let cut = cut(&read(Kind::Csv, format!("Date,What,Euros\n{rows}").as_bytes()).unwrap());
        assert!(cut.len() > 3);
        assert!(cut.iter().all(|p| p.heading == "Date,What,Euros"));
        assert!(cut[1].place.starts_with("rows "), "{}", cut[1].place);
    }
}

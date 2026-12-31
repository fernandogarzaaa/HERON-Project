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
pub(super) fn locate(blocks: &[Block], heading: &str, quote: &str) -> Option<String> {
    let needle = quote.split_whitespace().collect::<Vec<_>>().join(" ");
    if needle.is_empty() {
        return None;
    }
    let mut found = None;
    for group in blocks.chunk_by(together).filter(|g| g[0].heading == heading) {
        let mut text = String::new();
        let mut starts = Vec::new();
        for block in group {
            if block.text.trim().is_empty() {
                continue;
            }
            starts.push((text.len(), &block.at));
            let mut rest = block.text.as_str();
            while !rest.is_empty() {
                let (part, tail) = split_piece(rest);
                for word in part.split_whitespace() {
                    text.push_str(word);
                    text.push(' ');
                }
                let word = |c: char| c.is_ascii_alphanumeric() || c == '_';
                let in_token = (part.ends_with(word) && tail.starts_with(word))
                    || (part.ends_with(char::is_numeric) && tail.starts_with(|c: char| !c.is_whitespace()))
                    || (tail.starts_with(char::is_numeric) && part.ends_with(['.', ',', '+', '-', '$', '€', '£', '₱']));
                if in_token {
                    text.pop();
                }
                rest = tail;
            }
        }
        let mut from = 0;
        while let Some(offset) = text[from..].find(&needle) {
            let i = from + offset;
            from = i + text[i..].find(' ')? + 1;
            let end = i + needle.len();
            if (i > 0 && text.as_bytes()[i - 1] != b' ') || text.as_bytes()[end] != b' ' {
                continue;
            }
            if found.is_some() {
                return None;
            }
            let first = starts.partition_point(|(offset, _)| *offset <= i) - 1;
            let last = starts.partition_point(|(offset, _)| *offset < end) - 1;
            found = Some(place(starts[first].1, starts[last].1));
        }
    }
    found
}

fn split_piece(text: &str) -> (&str, &str) {
    let Some((limit, _)) = text.char_indices().nth(MAX) else { return (text, "") };
    let head = &text[..limit];
    let half = head.len() / 2;
    let end = |found: Option<usize>| found.filter(|at| *at > half);
    let cut = end(head.rfind(". ").map(|i| i + 1))
        .or_else(|| end(head.rfind(['。', '！', '？']).map(|i| i + '。'.len_utf8())))
        .or_else(|| end(head.rfind(char::is_whitespace)))
        .unwrap_or(limit);
    text.split_at(cut)
}

fn pieces(text: &str) -> Vec<&str> {
    let mut out = vec![];
    let mut rest = text;
    while !rest.is_empty() {
        let (part, tail) = split_piece(rest);
        let trimmed = part.trim();
        if !trimmed.is_empty() {
            out.push(trimmed);
        }
        rest = tail;
    }
    out
}

/// The passages of a file, at most [`MAX_PASSAGES`], and whether the file goes on after them.
pub fn cut_most(document: &super::extract::Document) -> (Vec<Passage>, bool) {
    let mut passages = cut(document);
    let more = passages.len() > MAX_PASSAGES;
    passages.truncate(MAX_PASSAGES);
    (passages, more || document.cut)
}

/// Every passage, or a few more than [`MAX_PASSAGES`] when there are that many.
fn cut(blocks: &[Block]) -> Vec<Passage> {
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
        if out.len() > MAX_PASSAGES {
            break;
        }
    }
    close(&mut open, &mut out);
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
    fn citations_find_unspaced_passages_at_sentence_and_length_breaks() {
        for separator in ["。", "！", "？", ""] {
            let first = "甲".repeat(if separator.is_empty() { MAX } else { 1_100 });
            let line = format!("{first}{separator}{}。", "乙".repeat(1_000));
            let blocks = read(Kind::Text, line.as_bytes()).unwrap();
            let indexed = cut(&blocks);
            assert_eq!(indexed.len(), 2);
            for passage in indexed {
                assert_eq!(locate(&blocks, &passage.heading, &passage.text).as_deref(), Some("line 1"));
            }
        }
    }

    #[test]
    fn an_unspaced_break_cannot_hide_duplicates_or_lengthen_an_amount() {
        let same = "語".repeat(MAX);
        let repeated = read(Kind::Text, same.repeat(2).as_bytes()).unwrap();
        assert_eq!(locate(&repeated, "", &same), None);
        let before = format!("{}1800", "甲".repeat(MAX - 4));
        for suffix in ["0", ".50", ",50", "%", "USD"] {
            let changed = read(Kind::Text, format!("{before}{suffix}").as_bytes()).unwrap();
            assert_eq!(locate(&changed, "", &before), None, "{suffix}");
        }
        let code = format!("{}AX", "乙".repeat(MAX - 2));
        let changed = read(Kind::Text, format!("{code}Z").as_bytes()).unwrap();
        assert_eq!(locate(&changed, "", &code), None);
    }

    #[test]
    fn citations_require_one_whole_match_even_when_occurrences_overlap() {
        let repeated = read(Kind::Text, b"go go\ngo").unwrap();
        assert_eq!(locate(&repeated, "", "go go"), None);
        let unique = read(Kind::Text, b"cargo go\ngo").unwrap();
        assert_eq!(locate(&unique, "", "go go").as_deref(), Some("lines 1–2"));
    }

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

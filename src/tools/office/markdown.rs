//! Markdown read into a small block model that every writer here renders: headings, paragraphs,
//! list items, quotes, code blocks and rules, with bold, italic, struck and code runs.

use pulldown_cmark::{Event, HeadingLevel, Options, Parser, Tag, TagEnd};

/// A run of text with its styling.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Span {
    pub text: String,
    pub bold: bool,
    pub italic: bool,
    pub code: bool,
    pub strike: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Block {
    /// Level 1 to 6.
    Heading(u8, Vec<Span>),
    Paragraph(Vec<Span>),
    /// A list item: depth from 0, and its number when the list is ordered.
    Item { depth: u8, number: Option<u64>, spans: Vec<Span> },
    Quote(Vec<Span>),
    Code(String),
    Rule,
}

impl Block {
    pub fn spans(&self) -> &[Span] {
        match self {
            Block::Heading(_, s) | Block::Paragraph(s) | Block::Quote(s) | Block::Item { spans: s, .. } => s,
            Block::Code(_) | Block::Rule => &[],
        }
    }
}

/// The plain text of some spans.
pub fn plain(spans: &[Span]) -> String {
    spans.iter().map(|s| s.text.as_str()).collect()
}

/// The deepest list nesting kept; deeper items are shown at this depth.
pub const MAX_DEPTH: u8 = 4;

pub fn parse(md: &str) -> Vec<Block> {
    let mut opts = Options::empty();
    opts.insert(Options::ENABLE_STRIKETHROUGH);
    let mut out = vec![];
    let mut spans: Vec<Span> = vec![];
    let (mut bold, mut italic, mut strike) = (0u32, 0u32, 0u32);
    // Lists: one entry per open list, with the next number when it is ordered.
    let mut lists: Vec<Option<u64>> = vec![];
    let mut item_number: Option<Option<u64>> = None;
    let mut in_quote = 0u32;
    let mut heading: Option<u8> = None;
    let mut code: Option<String> = None;
    // An open link: its address, and how much text there was before it.
    let mut link: Option<(String, usize)> = None;
    let push = |text: &str, spans: &mut Vec<Span>, (bold, italic, strike): (u32, u32, u32), code: bool| {
        if text.is_empty() {
            return;
        }
        let span = Span { text: text.to_string(), bold: bold > 0, italic: italic > 0, code, strike: strike > 0 };
        match spans.last_mut() {
            Some(last) if last.bold == span.bold && last.italic == span.italic && last.code == span.code && last.strike == span.strike => last.text.push_str(text),
            _ => spans.push(span),
        }
    };
    let flush = |spans: &mut Vec<Span>, out: &mut Vec<Block>, lists: &Vec<Option<u64>>, item_number: &mut Option<Option<u64>>, in_quote: u32, heading: Option<u8>| {
        // Trim the outer whitespace of the block.
        if let Some(first) = spans.first_mut() {
            first.text = first.text.trim_start().to_string();
        }
        if let Some(last) = spans.last_mut() {
            last.text = last.text.trim_end().to_string();
        }
        spans.retain(|s| !s.text.is_empty());
        if spans.is_empty() && item_number.is_none() {
            return;
        }
        let taken = std::mem::take(spans);
        let block = if let Some(level) = heading {
            Block::Heading(level, taken)
        } else if let Some(number) = item_number.take() {
            Block::Item { depth: (lists.len().saturating_sub(1) as u8).min(MAX_DEPTH), number, spans: taken }
        } else if in_quote > 0 {
            Block::Quote(taken)
        } else {
            Block::Paragraph(taken)
        };
        out.push(block);
    };
    for event in Parser::new_ext(md, opts) {
        match event {
            Event::Start(Tag::Heading { level, .. }) => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                heading = Some(match level {
                    HeadingLevel::H1 => 1,
                    HeadingLevel::H2 => 2,
                    HeadingLevel::H3 => 3,
                    HeadingLevel::H4 => 4,
                    HeadingLevel::H5 => 5,
                    HeadingLevel::H6 => 6,
                });
            }
            Event::End(TagEnd::Heading(_)) => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, heading);
                heading = None;
            }
            Event::Start(Tag::Paragraph) => {}
            Event::End(TagEnd::Paragraph) => flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None),
            Event::Start(Tag::List(start)) => {
                // A list inside an item ends that item's own text first.
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                lists.push(start);
            }
            Event::End(TagEnd::List(_)) => {
                lists.pop();
            }
            Event::Start(Tag::Item) => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                let number = match lists.last_mut() {
                    Some(Some(n)) => {
                        let this = *n;
                        *n += 1;
                        Some(this)
                    }
                    _ => None,
                };
                item_number = Some(number);
            }
            Event::End(TagEnd::Item) => flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None),
            Event::Start(Tag::BlockQuote(_)) => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                in_quote += 1;
            }
            Event::End(TagEnd::BlockQuote(_)) => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                in_quote = in_quote.saturating_sub(1);
            }
            Event::Start(Tag::CodeBlock(_)) => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                code = Some(String::new());
            }
            Event::End(TagEnd::CodeBlock) => {
                if let Some(text) = code.take() {
                    // The writers have no tab stops: a tab would become one space.
                    out.push(Block::Code(text.trim_end_matches('\n').replace('\t', "    ")));
                }
            }
            Event::Start(Tag::Strong) => bold += 1,
            Event::End(TagEnd::Strong) => bold = bold.saturating_sub(1),
            Event::Start(Tag::Emphasis) => italic += 1,
            Event::End(TagEnd::Emphasis) => italic = italic.saturating_sub(1),
            Event::Start(Tag::Strikethrough) => strike += 1,
            Event::End(TagEnd::Strikethrough) => strike = strike.saturating_sub(1),
            Event::Start(Tag::Link { dest_url, .. }) => link = Some((dest_url.to_string(), plain(&spans).len())),
            Event::End(TagEnd::Link) => {
                if let Some((to, from)) = link.take() {
                    if !to.starts_with('#') && plain(&spans).get(from..) != Some(to.as_str()) {
                        push(&format!(" ({to})"), &mut spans, (bold, italic, strike), false);
                    }
                }
            }
            Event::Text(t) => match code.as_mut() {
                Some(c) => c.push_str(&t),
                None => push(&t, &mut spans, (bold, italic, strike), false),
            },
            Event::Code(t) => push(&t, &mut spans, (bold, italic, strike), true),
            Event::SoftBreak | Event::HardBreak => push(" ", &mut spans, (bold, italic, strike), false),
            Event::Rule => {
                flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
                out.push(Block::Rule);
            }
            // Raw HTML, footnotes, images and the rest are kept as their text, or left out.
            Event::Html(t) | Event::InlineHtml(t) => push(&t, &mut spans, (bold, italic, strike), false),
            _ => {}
        }
    }
    flush(&mut spans, &mut out, &lists, &mut item_number, in_quote, None);
    out
}

/// One slide: a title and its points. Slides are separated by `---` or start at a level 1 or 2
/// heading. Paragraphs become points too.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct Slide {
    pub title: String,
    /// (depth, text)
    pub points: Vec<(u8, Vec<Span>)>,
}

pub fn slides(md: &str) -> Vec<Slide> {
    let mut out: Vec<Slide> = vec![];
    let mut current: Option<Slide> = None;
    for block in parse(md) {
        match block {
            Block::Rule => {
                if let Some(s) = current.take() {
                    out.push(s);
                }
            }
            Block::Heading(level, spans) if level <= 2 || current.as_ref().is_none_or(|s| s.title.is_empty()) => {
                let title = plain(&spans);
                match current.as_mut() {
                    Some(s) if s.title.is_empty() && s.points.is_empty() => s.title = title,
                    _ => {
                        if let Some(s) = current.take() {
                            out.push(s);
                        }
                        current = Some(Slide { title, points: vec![] });
                    }
                }
            }
            Block::Item { depth, spans, .. } => current.get_or_insert_with(Slide::default).points.push((depth, spans)),
            Block::Code(text) => current.get_or_insert_with(Slide::default).points.push((0, vec![Span { text, code: true, ..Default::default() }])),
            other => {
                let spans = other.spans().to_vec();
                if !spans.is_empty() {
                    current.get_or_insert_with(Slide::default).points.push((0, spans));
                }
            }
        }
    }
    out.extend(current);
    out.retain(|s| !s.title.is_empty() || !s.points.is_empty());
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn markdown_becomes_blocks_with_styles() {
        let b = parse("# Title\n\nSome **bold** and *it* and `code`.\n\n- one\n  - nested\n- two\n\n1. first\n2. second\n\n> quoted\n\n```\nfn x() {}\n```\n\n---\n");
        assert_eq!(b[0], Block::Heading(1, vec![Span { text: "Title".into(), ..Default::default() }]));
        let p = b[1].spans();
        assert!(p.iter().any(|s| s.bold && s.text == "bold") && p.iter().any(|s| s.italic && s.text == "it") && p.iter().any(|s| s.code && s.text == "code"));
        let items: Vec<(u8, Option<u64>, String)> = b.iter().filter_map(|x| if let Block::Item { depth, number, spans } = x { Some((*depth, *number, plain(spans))) } else { None }).collect();
        assert_eq!(items, vec![(0, None, "one".into()), (1, None, "nested".into()), (0, None, "two".into()), (0, Some(1), "first".into()), (0, Some(2), "second".into())]);
        assert!(b.contains(&Block::Quote(vec![Span { text: "quoted".into(), ..Default::default() }])));
        assert!(b.contains(&Block::Code("fn x() {}".into())));
        assert_eq!(b.last(), Some(&Block::Rule));
    }

    #[test]
    fn a_link_keeps_its_address() {
        let text = |md: &str| plain(parse(md)[0].spans());
        assert_eq!(text("See [the **plan**](https://example.com/plan) today."), "See the plan (https://example.com/plan) today.");
        assert_eq!(text("<https://example.com>"), "https://example.com");
        assert_eq!(text("[https://example.com](https://example.com)"), "https://example.com");
        assert_eq!(text("[above](#top) and [notes](notes.md)"), "above and notes (notes.md)");
    }

    #[test]
    fn slides_split_on_rules_and_headings() {
        let s = slides("# Plan\n\n- ship it\n- test it\n\n---\n\nIntro line\n\n## Risks\n\n1. scope\n   - creep\n");
        assert_eq!(s.len(), 3);
        assert_eq!((s[0].title.as_str(), s[0].points.len()), ("Plan", 2));
        assert_eq!((s[1].title.as_str(), plain(&s[1].points[0].1)), ("", "Intro line".to_string()));
        assert_eq!(s[2].title, "Risks");
        assert_eq!(s[2].points.iter().map(|(d, _)| *d).collect::<Vec<_>>(), vec![0, 1]);
        assert!(slides("").is_empty());
    }
}

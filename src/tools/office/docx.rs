//! Word documents (DOCX) from Markdown, as a minimal WordprocessingML package: the document, its
//! styles (Heading 1-6, Quote, Code) and numbering for bulleted and numbered lists. Opens in Word,
//! Pages, Google Docs and LibreOffice.

use super::markdown::{Block, Span};
use super::package::{xml, zip};
use anyhow::Result;

const DECL: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>";
const W: &str = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
const R: &str = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";

fn runs(spans: &[Span]) -> String {
    spans
        .iter()
        .map(|s| {
            let mut props = String::new();
            // In the order the schema has them.
            if s.code {
                props.push_str("<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/>");
            }
            if s.bold {
                props.push_str("<w:b/>");
            }
            if s.italic {
                props.push_str("<w:i/>");
            }
            if s.strike {
                props.push_str("<w:strike/>");
            }
            let props = if props.is_empty() { String::new() } else { format!("<w:rPr>{props}</w:rPr>") };
            format!("<w:r>{props}<w:t xml:space=\"preserve\">{}</w:t></w:r>", xml(&s.text))
        })
        .collect()
}

fn paragraph(style: Option<&str>, numbering: Option<(u32, u8)>, body: String) -> String {
    let mut props = String::new();
    if let Some(style) = style {
        props.push_str(&format!("<w:pStyle w:val=\"{style}\"/>"));
    }
    if let Some((num, level)) = numbering {
        props.push_str(&format!("<w:numPr><w:ilvl w:val=\"{level}\"/><w:numId w:val=\"{num}\"/></w:numPr>"));
    }
    let props = if props.is_empty() { String::new() } else { format!("<w:pPr>{props}</w:pPr>") };
    format!("<w:p>{props}{body}</w:p>")
}

/// `numId` 1 is every bulleted list. Each numbered list has its own, so that it counts from its own start.
const FIRST_NUMBERED: u32 = 2;

/// The numbered lists of a document: which one each block belongs to, and the depth and first number of each.
fn numbered_lists(blocks: &[Block]) -> (Vec<Option<u32>>, Vec<(u8, u64)>) {
    let mut lists: Vec<(u8, u64)> = vec![];
    // The list open at each depth, with the number its next item has.
    let mut open: Vec<Option<(u32, u64)>> = vec![];
    let of = blocks
        .iter()
        .map(|block| match block {
            Block::Item { depth, number, .. } => {
                let at = usize::from(*depth);
                open.resize(at + 1, None);
                let list = number.map(|n| match open[at] {
                    Some((list, next)) if next == n => (list, n + 1),
                    _ => {
                        lists.push((*depth, n));
                        (FIRST_NUMBERED + lists.len() as u32 - 1, n + 1)
                    }
                });
                open[at] = list;
                list.map(|(list, _)| list)
            }
            // A list goes on past a code block or a second paragraph inside an item. A heading ends it.
            Block::Heading(..) | Block::Rule => {
                open.clear();
                None
            }
            _ => None,
        })
        .collect();
    (of, lists)
}

fn document(blocks: &[Block], list_of: &[Option<u32>]) -> String {
    let mut body = String::new();
    for (block, list) in blocks.iter().zip(list_of) {
        body.push_str(&match block {
            Block::Heading(level, spans) => paragraph(Some(&format!("Heading{}", level.clamp(&1, &6))), None, runs(spans)),
            Block::Paragraph(spans) => paragraph(None, None, runs(spans)),
            Block::Quote(spans) => paragraph(Some("Quote"), None, runs(spans)),
            Block::Item { depth, spans, .. } => paragraph(Some("ListParagraph"), Some((list.unwrap_or(1), *depth)), runs(spans)),
            Block::Code(text) => text
                .split('\n')
                .map(|line| paragraph(Some("Code"), None, runs(&[Span { text: line.to_string(), code: true, ..Default::default() }])))
                .collect(),
            Block::Rule => "<w:p><w:pPr><w:pBdr><w:bottom w:val=\"single\" w:sz=\"6\" w:space=\"1\" w:color=\"999999\"/></w:pBdr></w:pPr></w:p>".to_string(),
        });
    }
    format!(
        "{DECL}<w:document xmlns:w=\"{W}\" xmlns:r=\"{R}\"><w:body>{body}<w:sectPr><w:pgSz w:w=\"11906\" w:h=\"16838\"/><w:pgMar w:top=\"1134\" w:right=\"1134\" w:bottom=\"1134\" w:left=\"1134\" w:header=\"709\" w:footer=\"709\" w:gutter=\"0\"/></w:sectPr></w:body></w:document>"
    )
}

fn styles() -> String {
    let heading = |n: u8, size: u32| {
        format!(
            "<w:style w:type=\"paragraph\" w:styleId=\"Heading{n}\"><w:name w:val=\"heading {n}\"/><w:basedOn w:val=\"Normal\"/><w:next w:val=\"Normal\"/><w:qFormat/>\
             <w:pPr><w:keepNext/><w:spacing w:before=\"240\" w:after=\"80\"/><w:outlineLvl w:val=\"{}\"/></w:pPr><w:rPr><w:b/><w:sz w:val=\"{size}\"/></w:rPr></w:style>",
            n - 1
        )
    };
    let headings: String = [(1, 40), (2, 32), (3, 28), (4, 24), (5, 22), (6, 22)].iter().map(|(n, s)| heading(*n, *s)).collect();
    format!(
        "{DECL}<w:styles xmlns:w=\"{W}\"><w:docDefaults><w:rPrDefault><w:rPr><w:rFonts w:ascii=\"Calibri\" w:hAnsi=\"Calibri\" w:cs=\"Calibri\"/><w:sz w:val=\"22\"/></w:rPr></w:rPrDefault>\
         <w:pPrDefault><w:pPr><w:spacing w:after=\"120\"/></w:pPr></w:pPrDefault></w:docDefaults>\
         <w:style w:type=\"paragraph\" w:default=\"1\" w:styleId=\"Normal\"><w:name w:val=\"Normal\"/><w:qFormat/></w:style>{headings}\
         <w:style w:type=\"paragraph\" w:styleId=\"ListParagraph\"><w:name w:val=\"List Paragraph\"/><w:basedOn w:val=\"Normal\"/><w:pPr><w:spacing w:after=\"40\"/></w:pPr></w:style>\
         <w:style w:type=\"paragraph\" w:styleId=\"Quote\"><w:name w:val=\"Quote\"/><w:basedOn w:val=\"Normal\"/><w:pPr><w:ind w:left=\"567\"/></w:pPr><w:rPr><w:i/><w:color w:val=\"555555\"/></w:rPr></w:style>\
         <w:style w:type=\"paragraph\" w:styleId=\"Code\"><w:name w:val=\"Code\"/><w:basedOn w:val=\"Normal\"/><w:pPr><w:spacing w:after=\"0\"/><w:ind w:left=\"284\"/></w:pPr><w:rPr><w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/><w:sz w:val=\"19\"/></w:rPr></w:style>\
         </w:styles>"
    )
}

fn numbering(lists: &[(u8, u64)]) -> String {
    let numbered: String = (FIRST_NUMBERED..)
        .zip(lists)
        .map(|(id, (depth, start))| format!("<w:num w:numId=\"{id}\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"{depth}\"><w:startOverride w:val=\"{start}\"/></w:lvlOverride></w:num>"))
        .collect();
    let levels = |bullet: bool| -> String {
        (0..=super::markdown::MAX_DEPTH)
            .map(|l| {
                let indent = 720 + l as u32 * 360;
                let (fmt, text) = if bullet { ("bullet", if l % 2 == 0 { "\u{2022}" } else { "\u{25e6}" }.to_string()) } else { ("decimal", format!("%{}.", l + 1)) };
                format!("<w:lvl w:ilvl=\"{l}\"><w:start w:val=\"1\"/><w:numFmt w:val=\"{fmt}\"/><w:lvlText w:val=\"{text}\"/><w:lvlJc w:val=\"left\"/><w:pPr><w:ind w:left=\"{indent}\" w:hanging=\"360\"/></w:pPr></w:lvl>")
            })
            .collect()
    };
    format!(
        "{DECL}<w:numbering xmlns:w=\"{W}\"><w:abstractNum w:abstractNumId=\"0\"><w:multiLevelType w:val=\"hybridMultilevel\"/>{}</w:abstractNum>\
         <w:abstractNum w:abstractNumId=\"1\"><w:multiLevelType w:val=\"hybridMultilevel\"/>{}</w:abstractNum>\
         <w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num>{numbered}</w:numbering>",
        levels(true),
        levels(false)
    )
}

fn core(title: &str) -> String {
    format!(
        "{DECL}<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>{}</dc:title><dc:creator>Heron</dc:creator></cp:coreProperties>",
        xml(title)
    )
}

/// A complete DOCX file for these blocks.
pub fn render(blocks: &[Block], title: &str) -> Result<Vec<u8>> {
    let (list_of, lists) = numbered_lists(blocks);
    let content_types = format!(
        "{DECL}<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\">\
         <Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>\
         <Override PartName=\"/word/document.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml\"/>\
         <Override PartName=\"/word/styles.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml\"/>\
         <Override PartName=\"/word/numbering.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.wordprocessingml.numbering+xml\"/>\
         <Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/></Types>"
    );
    let rels = format!(
        "{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\
         <Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument\" Target=\"word/document.xml\"/>\
         <Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>"
    );
    let doc_rels = format!(
        "{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\
         <Relationship Id=\"rId1\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>\
         <Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/numbering\" Target=\"numbering.xml\"/></Relationships>"
    );
    zip(&[
        ("[Content_Types].xml".into(), content_types),
        ("_rels/.rels".into(), rels),
        ("word/document.xml".into(), document(blocks, &list_of)),
        ("word/_rels/document.xml.rels".into(), doc_rels),
        ("word/styles.xml".into(), styles()),
        ("word/numbering.xml".into(), numbering(&lists)),
        ("docProps/core.xml".into(), core(title)),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tools::office::markdown::parse;
    use crate::tools::office::package::tests::{parts, well_formed};

    #[test]
    fn struck_text_stays_struck_and_code_keeps_its_tabs() {
        let p = parts(&render(&parse("Pay ~~50~~ 40\n\n```\nif a:\n\tb\n```\n"), "x").unwrap());
        let doc = &p["word/document.xml"];
        assert!(doc.contains("<w:rPr><w:strike/></w:rPr><w:t xml:space=\"preserve\">50</w:t>"), "{doc}");
        assert!(doc.contains(">    b</w:t>"), "{doc}");
    }

    #[test]
    fn each_numbered_list_counts_for_itself() {
        let md = "1. a\n2. b\n   1. inner\n3. c\n\ntext\n\n5. five\n6. six\n\n# Next\n\n1. again\n";
        let blocks = parse(md);
        let (of, lists) = numbered_lists(&blocks);
        assert_eq!(of.iter().flatten().copied().collect::<Vec<_>>(), [2, 2, 3, 2, 4, 4, 5]);
        assert_eq!(lists, [(0, 1), (1, 1), (0, 5), (0, 1)]);
        let p = parts(&render(&blocks, "t").unwrap());
        well_formed("word/numbering.xml", &p["word/numbering.xml"]);
        assert!(p["word/numbering.xml"].contains("<w:num w:numId=\"4\"><w:abstractNumId w:val=\"1\"/><w:lvlOverride w:ilvl=\"0\"><w:startOverride w:val=\"5\"/>"));
    }

    #[test]
    fn markdown_becomes_a_valid_docx() {
        let md = "# Plan & <goals>\n\nSome **bold** and *italic* and `code`.\n\n- one\n  - nested\n\n1. first\n\n> note\n\n```\nlet x = 1;\n```\n\n---\n";
        let bytes = render(&parse(md), "Plan & goals").unwrap();
        let p = parts(&bytes);
        assert_eq!(
            p.keys().map(String::as_str).collect::<Vec<_>>(),
            ["[Content_Types].xml", "_rels/.rels", "docProps/core.xml", "word/_rels/document.xml.rels", "word/document.xml", "word/numbering.xml", "word/styles.xml"]
        );
        for (name, text) in &p {
            well_formed(name, text);
        }
        // Every part the content types name is in the package, and every relationship target too.
        for name in p["[Content_Types].xml"].split("PartName=\"/").skip(1).map(|s| s.split('"').next().unwrap()) {
            assert!(p.contains_key(name), "{name}");
        }
        for target in p["word/_rels/document.xml.rels"].split("Target=\"").skip(1).map(|s| s.split('"').next().unwrap()) {
            assert!(p.contains_key(&format!("word/{target}")), "{target}");
        }
        let doc = &p["word/document.xml"];
        assert!(doc.contains("<w:pStyle w:val=\"Heading1\"/>") && doc.contains("Plan &amp; &lt;goals&gt;"));
        assert!(doc.contains("<w:b/>") && doc.contains("<w:i/>") && doc.contains("Courier New"));
        assert!(doc.contains("<w:ilvl w:val=\"1\"/><w:numId w:val=\"1\"/>"), "nested bullet");
        assert!(doc.contains("<w:numId w:val=\"2\"/>"), "numbered item");
        assert!(doc.contains("w:pStyle w:val=\"Quote\"") && doc.contains("w:pStyle w:val=\"Code\""));
        // Every style the document uses is defined.
        for style in doc.split("w:pStyle w:val=\"").skip(1).map(|s| s.split('"').next().unwrap()) {
            assert!(p["word/styles.xml"].contains(&format!("w:styleId=\"{style}\"")), "{style}");
        }
        assert!(p["docProps/core.xml"].contains("<dc:title>Plan &amp; goals</dc:title>"));
    }
}

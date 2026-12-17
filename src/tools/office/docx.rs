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
            if s.bold {
                props.push_str("<w:b/>");
            }
            if s.italic {
                props.push_str("<w:i/>");
            }
            if s.code {
                props.push_str("<w:rFonts w:ascii=\"Courier New\" w:hAnsi=\"Courier New\" w:cs=\"Courier New\"/>");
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

fn document(blocks: &[Block]) -> String {
    let mut body = String::new();
    for block in blocks {
        body.push_str(&match block {
            Block::Heading(level, spans) => paragraph(Some(&format!("Heading{}", level.clamp(&1, &6))), None, runs(spans)),
            Block::Paragraph(spans) => paragraph(None, None, runs(spans)),
            Block::Quote(spans) => paragraph(Some("Quote"), None, runs(spans)),
            // numId 1 is bullets, 2 numbers.
            Block::Item { depth, number, spans } => paragraph(Some("ListParagraph"), Some((if number.is_some() { 2 } else { 1 }, *depth)), runs(spans)),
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

fn numbering() -> String {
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
         <w:num w:numId=\"1\"><w:abstractNumId w:val=\"0\"/></w:num><w:num w:numId=\"2\"><w:abstractNumId w:val=\"1\"/></w:num></w:numbering>",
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
        ("word/document.xml".into(), document(blocks)),
        ("word/_rels/document.xml.rels".into(), doc_rels),
        ("word/styles.xml".into(), styles()),
        ("word/numbering.xml".into(), numbering()),
        ("docProps/core.xml".into(), core(title)),
    ])
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tools::office::markdown::parse;
    use crate::tools::office::package::tests::{parts, well_formed};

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

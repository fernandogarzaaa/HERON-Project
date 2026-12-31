//! Slide decks (PPTX) from Markdown: one slide per `---` or level 1-2 heading, a title and its
//! points. A minimal PresentationML package with one master, one layout and a theme, each slide's
//! text in its own boxes. Opens in PowerPoint and Keynote, which imports PPTX.

use super::markdown::{Slide, Span};
use super::package::{xml, zip};
use anyhow::Result;

const DECL: &str = "<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>";
const NS: &str = "xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\" xmlns:p=\"http://schemas.openxmlformats.org/presentationml/2006/main\"";
const REL: &str = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
/// 16:9, in EMU.
const SLIDE_W: u64 = 12_192_000;
const SLIDE_H: u64 = 6_858_000;
/// The most slides in one deck.
pub const MAX_SLIDES: usize = 200;

fn runs(spans: &[Span], size: u32) -> String {
    spans
        .iter()
        .map(|s| {
            let font = if s.code { "<a:latin typeface=\"Courier New\"/>" } else { "" };
            let strike = if s.strike { " strike=\"sngStrike\"" } else { "" };
            let props = format!("<a:rPr lang=\"en-US\" sz=\"{size}\" b=\"{}\" i=\"{}\"{strike} dirty=\"0\">{font}</a:rPr>", s.bold as u8, s.italic as u8);
            // Only a code block has lines of its own.
            let lines: Vec<String> = s.text.split('\n').map(|line| if line.is_empty() { String::new() } else { format!("<a:r>{props}<a:t>{}</a:t></a:r>", xml(line)) }).collect();
            lines.join(&format!("<a:br>{props}</a:br>"))
        })
        .collect()
}

fn text_box(id: u32, name: &str, (x, y, w, h): (u64, u64, u64, u64), paragraphs: String) -> String {
    format!(
        "<p:sp><p:nvSpPr><p:cNvPr id=\"{id}\" name=\"{name}\"/><p:cNvSpPr txBox=\"1\"/><p:nvPr/></p:nvSpPr>\
         <p:spPr><a:xfrm><a:off x=\"{x}\" y=\"{y}\"/><a:ext cx=\"{w}\" cy=\"{h}\"/></a:xfrm><a:prstGeom prst=\"rect\"><a:avLst/></a:prstGeom><a:noFill/></p:spPr>\
         <p:txBody><a:bodyPr wrap=\"square\" rtlCol=\"0\"><a:normAutofit/></a:bodyPr><a:lstStyle/>{paragraphs}</p:txBody></p:sp>"
    )
}

fn group_props() -> &'static str {
    "<p:nvGrpSpPr><p:cNvPr id=\"1\" name=\"\"/><p:cNvGrpSpPr/><p:nvPr/></p:nvGrpSpPr><p:grpSpPr><a:xfrm><a:off x=\"0\" y=\"0\"/><a:ext cx=\"0\" cy=\"0\"/><a:chOff x=\"0\" y=\"0\"/><a:chExt cx=\"0\" cy=\"0\"/></a:xfrm></p:grpSpPr>"
}

fn slide(s: &Slide) -> String {
    let mut shapes = String::new();
    let margin = 609_600;
    if !s.title.is_empty() {
        let title = format!("<a:p>{}</a:p>", runs(&[Span { text: s.title.clone(), bold: true, ..Default::default() }], 3600));
        shapes.push_str(&text_box(2, "Title", (margin, 457_200, SLIDE_W - 2 * margin, 1_143_000), title));
    }
    if !s.points.is_empty() {
        let body: String = s
            .points
            .iter()
            .map(|(depth, spans)| {
                let indent = 342_900 + *depth as u64 * 457_200;
                format!(
                    "<a:p><a:pPr marL=\"{indent}\" indent=\"-342900\" lvl=\"{depth}\"><a:buFont typeface=\"Arial\"/><a:buChar char=\"{}\"/></a:pPr>{}</a:p>",
                    if depth % 2 == 0 { "\u{2022}" } else { "\u{2013}" },
                    runs(spans, if *depth == 0 { 2400 } else { 2000 })
                )
            })
            .collect();
        let top = if s.title.is_empty() { 457_200 } else { 1_752_600 };
        shapes.push_str(&text_box(3, "Body", (margin, top, SLIDE_W - 2 * margin, SLIDE_H - top - 457_200), body));
    }
    format!("{DECL}<p:sld {NS}><p:cSld><p:spTree>{}{shapes}</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sld>", group_props())
}

fn master() -> String {
    format!(
        "{DECL}<p:sldMaster {NS}><p:cSld><p:bg><p:bgRef idx=\"1001\"><a:schemeClr val=\"bg1\"/></p:bgRef></p:bg><p:spTree>{}</p:spTree></p:cSld>\
         <p:clrMap bg1=\"lt1\" tx1=\"dk1\" bg2=\"lt2\" tx2=\"dk2\" accent1=\"accent1\" accent2=\"accent2\" accent3=\"accent3\" accent4=\"accent4\" accent5=\"accent5\" accent6=\"accent6\" hlink=\"hlink\" folHlink=\"folHlink\"/>\
         <p:sldLayoutIdLst><p:sldLayoutId id=\"2147483649\" r:id=\"rId1\"/></p:sldLayoutIdLst>\
         <p:txStyles><p:titleStyle><a:lvl1pPr><a:defRPr sz=\"3600\"/></a:lvl1pPr></p:titleStyle><p:bodyStyle><a:lvl1pPr><a:defRPr sz=\"2400\"/></a:lvl1pPr></p:bodyStyle><p:otherStyle><a:lvl1pPr><a:defRPr sz=\"1800\"/></a:lvl1pPr></p:otherStyle></p:txStyles></p:sldMaster>",
        group_props()
    )
}

fn layout() -> String {
    format!("{DECL}<p:sldLayout {NS} type=\"blank\" preserve=\"1\"><p:cSld name=\"Blank\"><p:spTree>{}</p:spTree></p:cSld><p:clrMapOvr><a:masterClrMapping/></p:clrMapOvr></p:sldLayout>", group_props())
}

fn theme() -> String {
    let fill = |c: &str| format!("<a:solidFill><a:schemeClr val=\"{c}\"/></a:solidFill>");
    let line = "<a:ln w=\"9525\"><a:solidFill><a:schemeClr val=\"phClr\"/></a:solidFill></a:ln>";
    let effect = "<a:effectStyle><a:effectLst/></a:effectStyle>";
    format!(
        "{DECL}<a:theme xmlns:a=\"http://schemas.openxmlformats.org/drawingml/2006/main\" name=\"Heron\"><a:themeElements>\
         <a:clrScheme name=\"Heron\"><a:dk1><a:srgbClr val=\"1F2328\"/></a:dk1><a:lt1><a:srgbClr val=\"FFFFFF\"/></a:lt1><a:dk2><a:srgbClr val=\"2F3B45\"/></a:dk2><a:lt2><a:srgbClr val=\"EEF1F3\"/></a:lt2>\
         <a:accent1><a:srgbClr val=\"3B6E8F\"/></a:accent1><a:accent2><a:srgbClr val=\"6A8F3B\"/></a:accent2><a:accent3><a:srgbClr val=\"B5853A\"/></a:accent3><a:accent4><a:srgbClr val=\"8F3B5E\"/></a:accent4>\
         <a:accent5><a:srgbClr val=\"3B8F86\"/></a:accent5><a:accent6><a:srgbClr val=\"6B5B95\"/></a:accent6><a:hlink><a:srgbClr val=\"0563C1\"/></a:hlink><a:folHlink><a:srgbClr val=\"954F72\"/></a:folHlink></a:clrScheme>\
         <a:fontScheme name=\"Heron\"><a:majorFont><a:latin typeface=\"Helvetica Neue\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:majorFont><a:minorFont><a:latin typeface=\"Helvetica Neue\"/><a:ea typeface=\"\"/><a:cs typeface=\"\"/></a:minorFont></a:fontScheme>\
         <a:fmtScheme name=\"Heron\"><a:fillStyleLst>{f}{f}{f}</a:fillStyleLst><a:lnStyleLst>{line}{line}{line}</a:lnStyleLst><a:effectStyleLst>{effect}{effect}{effect}</a:effectStyleLst><a:bgFillStyleLst>{f}{f}{f}</a:bgFillStyleLst></a:fmtScheme>\
         </a:themeElements></a:theme>",
        f = fill("phClr")
    )
}

/// A complete PPTX file for these slides. A deck with no slides gets one title slide.
pub fn render(slides: &[Slide], title: &str) -> Result<Vec<u8>> {
    let fallback = [Slide { title: title.to_string(), points: vec![] }];
    let slides = if slides.is_empty() { &fallback[..] } else { slides };
    anyhow::ensure!(slides.len() <= MAX_SLIDES, "a deck can have at most {MAX_SLIDES} slides");
    let n = slides.len();
    let mut overrides = String::from(
        "<Override PartName=\"/ppt/presentation.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.presentation.main+xml\"/>\
         <Override PartName=\"/ppt/slideMasters/slideMaster1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideMaster+xml\"/>\
         <Override PartName=\"/ppt/slideLayouts/slideLayout1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slideLayout+xml\"/>\
         <Override PartName=\"/ppt/theme/theme1.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.theme+xml\"/>\
         <Override PartName=\"/docProps/core.xml\" ContentType=\"application/vnd.openxmlformats-package.core-properties+xml\"/>",
    );
    for i in 1..=n {
        overrides.push_str(&format!("<Override PartName=\"/ppt/slides/slide{i}.xml\" ContentType=\"application/vnd.openxmlformats-officedocument.presentationml.slide+xml\"/>"));
    }
    let content_types = format!(
        "{DECL}<Types xmlns=\"http://schemas.openxmlformats.org/package/2006/content-types\"><Default Extension=\"rels\" ContentType=\"application/vnd.openxmlformats-package.relationships+xml\"/><Default Extension=\"xml\" ContentType=\"application/xml\"/>{overrides}</Types>"
    );
    let rels = format!(
        "{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">\
         <Relationship Id=\"rId1\" Type=\"{REL}/officeDocument\" Target=\"ppt/presentation.xml\"/>\
         <Relationship Id=\"rId2\" Type=\"http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties\" Target=\"docProps/core.xml\"/></Relationships>"
    );
    // rId1 master, rId2 theme, then one per slide.
    let mut pres_rels = format!("<Relationship Id=\"rId1\" Type=\"{REL}/slideMaster\" Target=\"slideMasters/slideMaster1.xml\"/><Relationship Id=\"rId2\" Type=\"{REL}/theme\" Target=\"theme/theme1.xml\"/>");
    let mut ids = String::new();
    for i in 1..=n {
        pres_rels.push_str(&format!("<Relationship Id=\"rId{}\" Type=\"{REL}/slide\" Target=\"slides/slide{i}.xml\"/>", i + 2));
        ids.push_str(&format!("<p:sldId id=\"{}\" r:id=\"rId{}\"/>", 255 + i, i + 2));
    }
    let presentation = format!(
        "{DECL}<p:presentation {NS} saveSubsetFonts=\"1\"><p:sldMasterIdLst><p:sldMasterId id=\"2147483648\" r:id=\"rId1\"/></p:sldMasterIdLst><p:sldIdLst>{ids}</p:sldIdLst>\
         <p:sldSz cx=\"{SLIDE_W}\" cy=\"{SLIDE_H}\"/><p:notesSz cx=\"6858000\" cy=\"9144000\"/></p:presentation>"
    );
    let layout_rel = format!("{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"{REL}/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/></Relationships>");
    let core = format!(
        "{DECL}<cp:coreProperties xmlns:cp=\"http://schemas.openxmlformats.org/package/2006/metadata/core-properties\" xmlns:dc=\"http://purl.org/dc/elements/1.1/\"><dc:title>{}</dc:title><dc:creator>Heron</dc:creator></cp:coreProperties>",
        xml(title)
    );
    let mut parts: Vec<(String, String)> = vec![
        ("[Content_Types].xml".into(), content_types),
        ("_rels/.rels".into(), rels),
        ("docProps/core.xml".into(), core),
        ("ppt/presentation.xml".into(), presentation),
        ("ppt/_rels/presentation.xml.rels".into(), format!("{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\">{pres_rels}</Relationships>")),
        ("ppt/slideMasters/slideMaster1.xml".into(), master()),
        (
            "ppt/slideMasters/_rels/slideMaster1.xml.rels".into(),
            format!("{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"{REL}/slideLayout\" Target=\"../slideLayouts/slideLayout1.xml\"/><Relationship Id=\"rId2\" Type=\"{REL}/theme\" Target=\"../theme/theme1.xml\"/></Relationships>"),
        ),
        ("ppt/slideLayouts/slideLayout1.xml".into(), layout()),
        (
            "ppt/slideLayouts/_rels/slideLayout1.xml.rels".into(),
            format!("{DECL}<Relationships xmlns=\"http://schemas.openxmlformats.org/package/2006/relationships\"><Relationship Id=\"rId1\" Type=\"{REL}/slideMaster\" Target=\"../slideMasters/slideMaster1.xml\"/></Relationships>"),
        ),
        ("ppt/theme/theme1.xml".into(), theme()),
    ];
    for (i, s) in slides.iter().enumerate() {
        parts.push((format!("ppt/slides/slide{}.xml", i + 1), slide(s)));
        parts.push((format!("ppt/slides/_rels/slide{}.xml.rels", i + 1), layout_rel.clone()));
    }
    zip(&parts)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::tools::office::markdown::slides;
    use crate::tools::office::package::tests::{parts, well_formed};

    /// Resolve a relationship target against the part that holds the relationship.
    fn resolve(rels_part: &str, target: &str) -> String {
        let owner_dir = rels_part.rsplit_once("_rels/").map(|(d, _)| d).unwrap_or("");
        let mut segs: Vec<&str> = owner_dir.split('/').filter(|s| !s.is_empty()).collect();
        for seg in target.split('/') {
            match seg {
                ".." => {
                    segs.pop();
                }
                s => segs.push(s),
            }
        }
        segs.join("/")
    }

    #[test]
    fn markdown_becomes_a_valid_pptx() {
        let deck = slides("# Q3 plan & <scope>\n\n- **ship** it\n  - by Friday\n- test it\n\n---\n\n## Risks\n\n1. scope `creep`\n");
        let bytes = render(&deck, "Q3 plan").unwrap();
        let p = parts(&bytes);
        for (name, text) in &p {
            well_formed(name, text);
        }
        assert!(p.contains_key("ppt/slides/slide1.xml") && p.contains_key("ppt/slides/slide2.xml") && !p.contains_key("ppt/slides/slide3.xml"));
        // Every declared part exists, and every relationship points at a part in the package.
        for name in p["[Content_Types].xml"].split("PartName=\"/").skip(1).map(|s| s.split('"').next().unwrap()) {
            assert!(p.contains_key(name), "{name}");
        }
        for (rels_part, text) in p.iter().filter(|(n, _)| n.ends_with(".rels")) {
            for target in text.split("Target=\"").skip(1).map(|s| s.split('"').next().unwrap()) {
                let resolved = resolve(rels_part, target);
                assert!(p.contains_key(&resolved), "{rels_part} -> {target} ({resolved})");
            }
        }
        // The presentation lists each slide once, by a relationship it has.
        let pres = &p["ppt/presentation.xml"];
        assert_eq!(pres.matches("<p:sldId ").count(), 2);
        for rid in pres.split("<p:sldId ").skip(1).map(|s| s.split("r:id=\"").nth(1).unwrap().split('"').next().unwrap()) {
            assert!(p["ppt/_rels/presentation.xml.rels"].contains(&format!("Id=\"{rid}\"")), "{rid}");
        }
        let s1 = &p["ppt/slides/slide1.xml"];
        assert!(s1.contains("Q3 plan &amp; &lt;scope&gt;"));
        assert!(s1.contains("b=\"1\"") && s1.contains("lvl=\"1\""), "bold run and a nested point");
        assert!(p["ppt/slides/slide2.xml"].contains("Courier New"));
    }

    #[test]
    fn code_keeps_its_lines_and_struck_text_stays_struck() {
        let p = parts(&render(&slides("# Plan\n\nPay ~~50~~ 40\n\n```\ndef f():\n\n\treturn 1\n```\n"), "x").unwrap());
        let slide = &p["ppt/slides/slide1.xml"];
        well_formed("slide1", slide);
        assert!(slide.contains("strike=\"sngStrike\"") && slide.matches("strike=").count() == 1, "{slide}");
        assert!(slide.contains("<a:t>def f():</a:t>") && slide.contains("<a:t>    return 1</a:t>"), "{slide}");
        assert_eq!(slide.matches("<a:br>").count(), 2, "{slide}");
    }

    #[test]
    fn an_empty_deck_gets_a_title_slide_and_huge_decks_are_refused() {
        let p = parts(&render(&[], "Empty").unwrap());
        assert!(p["ppt/slides/slide1.xml"].contains("Empty"));
        let many: Vec<Slide> = (0..=MAX_SLIDES).map(|i| Slide { title: format!("S{i}"), points: vec![] }).collect();
        assert!(render(&many, "x").is_err());
    }
}

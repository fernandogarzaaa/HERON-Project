//! Office Open XML packages (DOCX and PPTX) are zip files of XML parts.

use anyhow::Result;
use std::io::Write;

/// Text escaped for XML element content and attribute values.
pub fn xml(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        match c {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&apos;"),
            // Characters XML 1.0 does not allow are dropped; tabs and newlines become spaces.
            '\t' | '\n' | '\r' => out.push(' '),
            c if (c as u32) < 0x20 || c == '\u{fffe}' || c == '\u{ffff}' => {}
            c => out.push(c),
        }
    }
    out
}

/// A zip of the given parts, in order, deflated. `[Content_Types].xml` must be first.
pub fn zip(parts: &[(String, String)]) -> Result<Vec<u8>> {
    let mut buf = std::io::Cursor::new(Vec::new());
    {
        let mut w = zip::ZipWriter::new(&mut buf);
        let opts = zip::write::SimpleFileOptions::default().compression_method(zip::CompressionMethod::Deflated);
        for (name, body) in parts {
            w.start_file(name.as_str(), opts)?;
            w.write_all(body.as_bytes())?;
        }
        w.finish()?;
    }
    Ok(buf.into_inner())
}

#[cfg(test)]
pub(crate) mod tests {
    use std::io::Read;

    /// Every part of a package, by name.
    pub(crate) fn parts(bytes: &[u8]) -> std::collections::BTreeMap<String, String> {
        let mut z = zip::ZipArchive::new(std::io::Cursor::new(bytes)).expect("a zip file");
        let mut out = std::collections::BTreeMap::new();
        for i in 0..z.len() {
            let mut f = z.by_index(i).unwrap();
            let name = f.name().expect("a readable part name").to_string();
            let mut s = String::new();
            f.read_to_string(&mut s).unwrap();
            out.insert(name, s);
        }
        out
    }

    /// A small well-formedness check: every tag opened is closed in order, and every attribute
    /// value is quoted. Enough to catch a broken writer; not a full XML parser.
    pub(crate) fn well_formed(name: &str, text: &str) {
        let body = text.strip_prefix("<?xml version=\"1.0\" encoding=\"UTF-8\" standalone=\"yes\"?>").unwrap_or_else(|| panic!("{name}: no XML declaration"));
        let mut stack: Vec<String> = vec![];
        let mut rest = body;
        while let Some(start) = rest.find('<') {
            let after = &rest[start + 1..];
            let end = after.find('>').unwrap_or_else(|| panic!("{name}: unclosed tag"));
            let tag = &after[..end];
            assert!(!tag.contains('<'), "{name}: a < inside a tag: {tag}");
            assert_eq!(tag.matches('"').count() % 2, 0, "{name}: unquoted attribute in {tag}");
            if let Some(close) = tag.strip_prefix('/') {
                let open = stack.pop().unwrap_or_else(|| panic!("{name}: </{close}> closes nothing"));
                assert_eq!(open, close, "{name}: <{open}> closed by </{close}>");
            } else if !tag.ends_with('/') {
                stack.push(tag.split_whitespace().next().unwrap().to_string());
            }
            rest = &after[end + 1..];
        }
        assert!(stack.is_empty(), "{name}: left open: {stack:?}");
        assert_eq!(stack.len(), 0);
        let text_outside_tags: String = body.split('<').map(|s| s.split_once('>').map(|(_, t)| t).unwrap_or(s)).collect();
        for amp in text_outside_tags.match_indices('&') {
            let tail = &text_outside_tags[amp.0..];
            assert!(["&amp;", "&lt;", "&gt;", "&quot;", "&apos;"].iter().any(|e| tail.starts_with(e)), "{name}: a bare & in text");
        }
    }

    #[test]
    fn xml_escapes_and_drops_what_xml_cannot_hold() {
        assert_eq!(super::xml("a<b>&\"c'\u{1}\td"), "a&lt;b&gt;&amp;&quot;c&apos; d");
    }
}

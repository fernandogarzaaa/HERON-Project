use regex::{Regex, RegexBuilder};

const LATIN: &[&str] = &[
    "aàáâãäåāăąǎ", "cçćĉċč", "dď", "eèéêëēĕėęě", "gĝğġģ", "hĥ",
    "iìíîïĩīĭįǐ", "jĵ", "kķ", "lĺļľ", "nñńņň", "oòóôõöōŏőǒ",
    "rŕŗř", "sśŝşš", "tţť", "uùúûüũūŭůűųǔ", "wŵẁẃẅ", "yýÿŷỳ", "zźżž",
];

pub(crate) fn literal(text: &str) -> Result<Regex, regex::Error> {
    let mut pattern = String::new();
    let mut latin = false;
    for c in text.chars() {
        if latin && matches!(c, '\u{0300}'..='\u{036f}') {
            continue;
        }
        let lower = c.to_lowercase().next().unwrap_or(c);
        let family = LATIN.iter().find(|letters| letters.contains(lower));
        latin = family.is_some();
        if let Some(letters) = family {
            pattern.push('[');
            pattern.push_str(letters);
            pattern.push_str(r"][\x{0300}-\x{036f}]*");
        } else {
            pattern.push_str(&regex::escape(&c.to_string()));
        }
    }
    RegexBuilder::new(&pattern).case_insensitive(true).build()
}

pub(super) fn words(text: &str) -> Vec<String> {
    let plain: String = text.chars().filter(|c| !matches!(*c, '\u{0300}'..='\u{036f}')).collect();
    plain.split(|c: char| !c.is_alphanumeric()).filter(|s| !s.is_empty()).map(str::to_lowercase).collect()
}

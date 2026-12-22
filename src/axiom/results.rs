//! Tool results: drop terminal noise, send a repeated result once, and say where the useful lines
//! of a stored result are.

use crate::llm::Message;
use serde_json::Value;
use std::borrow::Cow;
use std::collections::BTreeMap;

/// Lines repeated at least this often in a row become one line and a count.
const MIN_REPEATS: usize = 4;

/// A result shorter than this is repeated as it is: the note would not be much shorter.
const MIN_DUPLICATE_BYTES: usize = 600;

/// JSON larger than this is not reformatted.
const MAX_JSON: usize = 2 * 1024 * 1024;

/// A line longer than this means the JSON was written for machines, not lines.
const LONG_LINE: usize = 1_000;

const OUTLINE_LINES: usize = 32;
const OUTLINE_BYTES: usize = 1_600;
const OUTLINE_WIDTH: usize = 110;

/// Tools whose output is what a terminal showed.
pub fn is_terminal(tool: &str) -> bool {
    matches!(tool, "shell" | "vm_exec")
}

/// Terminal output as a person would have seen it: no colour codes, only the last state of a
/// progress line, and a run of identical lines written once with its count.
pub fn tidy(text: &str) -> Cow<'_, str> {
    let noisy = text.contains('\x1b') || text.contains('\r');
    if !noisy && !has_run(text) {
        return Cow::Borrowed(text);
    }
    let plain = if text.contains('\x1b') { strip_escapes(text) } else { text.to_string() };
    let mut out = String::with_capacity(plain.len());
    let lines: Vec<&str> = plain.split('\n').map(settled).collect();
    let mut i = 0;
    while i < lines.len() {
        let same = lines[i..].iter().take_while(|l| **l == lines[i]).count();
        if i > 0 {
            out.push('\n');
        }
        out.push_str(lines[i]);
        if same >= MIN_REPEATS {
            out.push_str(&format!("\n[the line above appears {same} times in a row]"));
            i += same;
        } else {
            i += 1;
        }
    }
    Cow::Owned(out)
}

fn has_run(text: &str) -> bool {
    let (mut last, mut run) = (None, 0);
    for line in text.split('\n') {
        run = if last == Some(line) { run + 1 } else { 1 };
        if run >= MIN_REPEATS {
            return true;
        }
        last = Some(line);
    }
    false
}

/// What a line showed once its carriage returns had run. A Windows line ending is not one of them.
fn settled(line: &str) -> &str {
    let line = line.strip_suffix('\r').unwrap_or(line);
    line.rsplit('\r').find(|part| !part.is_empty()).unwrap_or("")
}

fn strip_escapes(text: &str) -> String {
    static CODES: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    // Colour and cursor codes (CSI), titles and links (OSC), and two-character codes.
    let codes = CODES.get_or_init(|| regex::Regex::new(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\)|[@-Z\\-_])").unwrap());
    codes.replace_all(text, "").into_owned()
}

/// A note in place of `result` when an earlier message in this conversation already says exactly
/// this. `None` when it should be sent.
pub fn duplicate_note(messages: &[Message], tool: &str, result: &str) -> Option<String> {
    if result.len() < MIN_DUPLICATE_BYTES || result.starts_with("Error:") || result.starts_with("Permission denied:") {
        return None;
    }
    let at = messages.iter().rposition(|m| m.role == "tool" && m.text() == result)?;
    let earlier = crate::context_arch::tool_name_at(messages, at);
    let back = messages[at..].iter().filter(|m| m.role == "tool").count();
    let which = if back == 1 { "the previous tool result".to_string() } else { format!("the tool result {back} results back") };
    let note = format!("[Unchanged: this {tool} call returned exactly what {earlier} returned in {which} ({} bytes). Use that; it is not repeated here.]", result.len());
    Some(if crate::context_arch::text_is_outside(result) { crate::util::wrap_untrusted(crate::context_arch::outside_source(result).unwrap_or(tool), &note) } else { note })
}

/// JSON on very long lines, one value per line, so a line range can be read. Only whitespace
/// between values changes. `None` when the text is not such JSON.
pub fn json_lines(body: &str) -> Option<String> {
    let t = body.trim();
    if body.len() > MAX_JSON || !t.starts_with(['{', '[']) || !body.lines().any(|l| l.len() > LONG_LINE) {
        return None;
    }
    serde_json::from_str::<serde::de::IgnoredAny>(t).ok()?;
    let mut out = String::with_capacity(t.len() * 5 / 4);
    layout(t.as_bytes(), t, &mut out);
    Some(out)
}

/// Lay out validated JSON. A container that fits on a short line stays on one.
fn layout(b: &[u8], t: &str, out: &mut String) {
    const SHORT: usize = 140;
    let close = matching(b);
    let mut depth = 0usize;
    let mut i = 0;
    let newline = |out: &mut String, depth: usize| {
        out.push('\n');
        out.extend(std::iter::repeat_n(' ', depth));
    };
    while i < b.len() {
        match b[i] {
            b'"' => {
                let end = string_end(b, i);
                out.push_str(&t[i..end]);
                i = end;
                continue;
            }
            b'{' | b'[' => {
                let end = close[&i];
                if end - i <= SHORT && !t[i..end].contains('\n') {
                    out.push_str(&t[i..=end]);
                    i = end + 1;
                    continue;
                }
                out.push(b[i] as char);
                depth += 1;
                newline(out, depth);
            }
            b'}' | b']' => {
                depth = depth.saturating_sub(1);
                newline(out, depth);
                out.push(b[i] as char);
            }
            b',' => {
                out.push(',');
                newline(out, depth);
            }
            b' ' | b'\t' | b'\n' | b'\r' => {}
            // Outside strings, JSON is ASCII.
            c => out.push(c as char),
        }
        i += 1;
    }
}

fn string_end(b: &[u8], start: usize) -> usize {
    let mut i = start + 1;
    while i < b.len() && b[i] != b'"' {
        i += if b[i] == b'\\' { 2 } else { 1 };
    }
    (i + 1).min(b.len())
}

fn matching(b: &[u8]) -> std::collections::HashMap<usize, usize> {
    let (mut open, mut pairs, mut i) = (vec![], std::collections::HashMap::new(), 0);
    while i < b.len() {
        match b[i] {
            b'"' => {
                i = string_end(b, i);
                continue;
            }
            b'{' | b'[' => open.push(i),
            b'}' | b']' => {
                if let Some(o) = open.pop() {
                    pairs.insert(o, i);
                }
            }
            _ => {}
        }
        i += 1;
    }
    pairs
}

/// The lines of a long result worth knowing about before reading it: the shape of JSON, the
/// declarations of code, the failures in a log, the headings of a page. `skip` lines at the start
/// and `tail` at the end are already shown. Each entry carries its line number, so the model can
/// read that range and not the whole.
pub fn outline(body: &str, lines: &[&str], skip: usize, tail: usize) -> Vec<String> {
    let t = body.trim_start();
    if body.len() <= MAX_JSON && t.starts_with(['{', '[']) {
        if let Ok(v) = serde_json::from_str::<Value>(t) {
            return clip(json_shape(&v));
        }
    }
    let hidden = skip..lines.len().saturating_sub(tail);
    let pick = |test: &dyn Fn(&str) -> bool| -> Vec<usize> { hidden.clone().filter(|i| test(unnumbered(lines[*i]))).collect() };
    let decls = pick(&is_declaration);
    // A log mentions "class" or "type" now and then; code declares something every few dozen lines.
    let chosen = if decls.len() >= 3 && decls.len() * 60 >= hidden.len() {
        shallowest(decls, lines)
    } else {
        let faults = pick(&is_fault);
        if !faults.is_empty() {
            ends(faults, 14, 6)
        } else {
            let heads = pick(&|l| l.starts_with('#') && l.trim_start_matches('#').starts_with(' '));
            ends(heads, OUTLINE_LINES, 0)
        }
    };
    clip(chosen.into_iter().map(|i| format!("{:>5}|{}", i + 1, short(lines[i].trim_end()))).collect())
}

fn clip(entries: Vec<String>) -> Vec<String> {
    let mut used = 0;
    entries
        .into_iter()
        .take(OUTLINE_LINES)
        .take_while(|e| {
            used += e.len() + 1;
            used <= OUTLINE_BYTES
        })
        .collect()
}

fn short(line: &str) -> String {
    if line.chars().count() <= OUTLINE_WIDTH {
        return line.to_string();
    }
    format!("{}…", line.chars().take(OUTLINE_WIDTH).collect::<String>())
}

/// First `head` and last `tail` of a long list.
fn ends(found: Vec<usize>, head: usize, tail: usize) -> Vec<usize> {
    if found.len() <= head + tail {
        return found;
    }
    let mut kept = found[..head].to_vec();
    kept.extend(&found[found.len() - tail..]);
    kept
}

/// The outermost declarations first when there are too many to list.
fn shallowest(mut found: Vec<usize>, lines: &[&str]) -> Vec<usize> {
    if found.len() > OUTLINE_LINES {
        found.sort_by_key(|i| {
            let line = unnumbered(lines[*i]);
            (line.len() - line.trim_start().len(), *i)
        });
        found.truncate(OUTLINE_LINES);
        found.sort_unstable();
    }
    found
}

/// `read_file` numbers its lines ("   12\tfn main"). The number is not part of the text.
fn unnumbered(line: &str) -> &str {
    match line.split_once('\t') {
        Some((n, rest)) if !n.trim().is_empty() && n.trim().bytes().all(|b| b.is_ascii_digit()) => rest,
        _ => line,
    }
}

fn is_declaration(line: &str) -> bool {
    static DECL: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    DECL.get_or_init(|| {
        regex::Regex::new(r"^\s*(?:(?:pub(?:\([a-z ]+\))?|public|private|protected|internal|export|default|async|static|final|abstract|open|override|unsafe)\s+)*(?:(?:fn|func|def|function|struct|enum|trait|impl|interface|class|protocol|extension|mod|namespace)\b[ <(]|(?:type|const)\s+[A-Za-z_]\w*\s*[:=<])").unwrap()
    })
    .is_match(line)
}

fn is_fault(line: &str) -> bool {
    static FAULT: std::sync::OnceLock<regex::Regex> = std::sync::OnceLock::new();
    FAULT.get_or_init(|| regex::Regex::new(r"(?i)\b(?:errors?|failed|failures?|panicked|exception|fatal|traceback|warnings?)\b").unwrap()).is_match(line)
}

/// What a JSON value holds: its keys, how many items, each item's fields, and the counts of a
/// field that takes only a few values.
fn json_shape(v: &Value) -> Vec<String> {
    match v {
        Value::Array(items) => vec![format!("JSON: {}", array_shape(items))],
        Value::Object(map) => {
            let mut out = vec![format!("JSON object with {} keys", map.len())];
            for (k, v) in map {
                out.push(match v {
                    Value::Array(items) => format!("{}: {}", short(k), array_shape(items)),
                    Value::Object(inner) => format!("{}: object with keys {}", short(k), short(&inner.keys().cloned().collect::<Vec<_>>().join(", "))),
                    other => format!("{}: {}", short(k), one_value(other)),
                });
            }
            out
        }
        _ => vec![],
    }
}

fn one_value(v: &Value) -> String {
    let text = v.to_string();
    if text.chars().count() <= 60 { text } else { format!("{}… ({} characters)", text.chars().take(60).collect::<String>(), text.chars().count()) }
}

fn array_shape(items: &[Value]) -> String {
    let objects: Vec<_> = items.iter().filter_map(Value::as_object).collect();
    if objects.is_empty() || objects.len() != items.len() {
        return format!("{} items", items.len());
    }
    let mut fields: BTreeMap<&str, (&'static str, BTreeMap<&str, usize>, usize)> = BTreeMap::new();
    for o in &objects {
        for (k, v) in o.iter() {
            let f = fields.entry(k).or_insert((kind(v), BTreeMap::new(), 0));
            f.2 += 1;
            if let Value::String(s) = v {
                if f.1.len() <= 4 {
                    *f.1.entry(s).or_insert(0) += 1;
                }
            }
        }
    }
    let list: Vec<String> = fields
        .iter()
        .map(|(k, (kind, values, seen))| {
            // Counts only when every item was counted, there are few values, and they are labels.
            let counted = values.values().sum::<usize>() == *seen && *seen == objects.len();
            if counted && objects.len() >= 3 && (1..=4).contains(&values.len()) && values.keys().all(|v| v.len() <= 24) {
                let counts: Vec<String> = values.iter().map(|(v, n)| format!("{v:?} x{n}")).collect();
                format!("{k} ({})", counts.join(", "))
            } else {
                format!("{k} ({kind})")
            }
        })
        .collect();
    let mut text = format!("{} objects with {}", items.len(), list.join(", "));
    if text.chars().count() > 700 {
        text = format!("{}…", text.chars().take(700).collect::<String>());
    }
    text
}

fn kind(v: &Value) -> &'static str {
    match v {
        Value::Null => "null",
        Value::Bool(_) => "bool",
        Value::Number(_) => "number",
        Value::String(_) => "text",
        Value::Array(_) => "list",
        Value::Object(_) => "object",
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn terminal_noise_goes_and_every_distinct_line_stays() {
        let raw = "\x1b[32mok\x1b[0m\r\nDownloading 1%\rDownloading 50%\rDownloading 100%\nwait\nwait\nwait\nwait\nwait\ndone\n";
        assert_eq!(tidy(raw), "ok\nDownloading 100%\nwait\n[the line above appears 5 times in a row]\ndone\n");
        assert!(matches!(tidy("a\na\na\nb  \n\tc"), Cow::Borrowed(_)), "clean text is not touched");
        assert_eq!(tidy("\x1b]0;title\x07x\x1b]8;;https://a.b\x1b\\link\x1b]8;;\x1b\\"), "xlink");
    }

    #[test]
    fn a_repeated_result_is_sent_once() {
        let body = "line of output\n".repeat(60);
        let msgs = vec![Message::user("x"), Message::tool("a", body.clone())];
        let note = duplicate_note(&msgs, "read_file", &body).unwrap();
        assert!(note.contains("the previous tool result") && note.len() < 250, "{note}");
        assert!(duplicate_note(&msgs, "read_file", &format!("{body}!")).is_none());
        assert!(duplicate_note(&[Message::tool("a", "short")], "shell", "short").is_none());
        let failed = format!("Error: {body}");
        assert!(duplicate_note(&[Message::tool("a", failed.clone())], "shell", &failed).is_none(), "a failure is always shown");
        // The user pasting the same text is not a tool result to point at.
        assert!(duplicate_note(&[Message::user(body.clone())], "read_file", &body).is_none());
    }

    #[test]
    fn a_repeated_outside_result_stays_marked_as_outside() {
        let page = crate::util::wrap_untrusted("web_fetch", &"page text ".repeat(100));
        let note = duplicate_note(&[Message::tool("a", page.clone())], "web_fetch", &page).unwrap();
        assert!(crate::context_arch::text_is_outside(&note));
    }

    #[test]
    fn json_on_one_line_becomes_lines_with_the_same_values() {
        let v = json!({"items": (0..60).map(|i| json!({"id": i, "s": "a, {b} [c] \"q\" \\ é", "n": 1.50})).collect::<Vec<_>>(), "big": 1});
        let raw = v.to_string().replace("\"big\":1", "\"big\":123456789012345678901234567890.10");
        let laid = json_lines(&raw).unwrap();
        assert!(laid.lines().count() > 60 && laid.lines().all(|l| l.len() < 200));
        assert!(laid.contains("123456789012345678901234567890.10"), "numbers keep every digit");
        assert_eq!(serde_json::from_str::<Value>(&laid).unwrap(), serde_json::from_str::<Value>(&raw).unwrap());
        assert!(json_lines("{\"a\": 1}").is_none() && json_lines(&format!("[{}", "1,".repeat(900))).is_none());
    }

    #[test]
    fn outlines_point_at_the_useful_lines() {
        let list = json!((0..40).map(|i| json!({"id": i, "state": if i % 4 == 0 { "open" } else { "closed" }, "title": format!("issue {i}")})).collect::<Vec<_>>()).to_string();
        let shape = outline(&list, &[list.as_str()], 0, 0);
        assert_eq!(shape, [r#"JSON: 40 objects with id (number), state ("closed" x30, "open" x10), title (text)"#]);

        let mut log: Vec<String> = (0..300).map(|i| format!("compiling part {i}")).collect();
        log[150] = "error[E0308]: mismatched types".into();
        let refs: Vec<&str> = log.iter().map(String::as_str).collect();
        assert_eq!(outline(&log.join("\n"), &refs, 12, 6), ["  151|error[E0308]: mismatched types"]);

        let code: Vec<String> = (0..50).flat_map(|i| [format!("{:>5}\tpub fn f{i}() {{", i * 3 + 1), "\tbody".into(), "}".into()]).collect();
        let refs: Vec<&str> = code.iter().map(String::as_str).collect();
        let found = outline(&code.join("\n"), &refs, 12, 6);
        assert!(found[0].contains("pub fn f4()") && found.len() <= OUTLINE_LINES, "{found:?}");
        assert!(outline("plain\ntext", &["plain", "text"], 0, 0).is_empty());
    }
}

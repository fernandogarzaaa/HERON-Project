//! Redact secrets at the trace boundary, before anything is stored or exported.

use regex::Regex;
use serde_json::{Map, Value};
use std::sync::OnceLock;

/// Field names whose values are never kept, even when the text does not look like a known key.
const SENSITIVE_KEYS: &[&str] = &[
    "password", "passwd", "secret", "token", "api_key", "apikey", "authorization",
    "auth", "credential", "credentials", "cookie", "set_cookie", "private_key", "access_token",
    "refresh_token", "client_secret", "session_token", "x_heron_token", "bearer",
];

const MAX_TEXT: usize = 4_000;

fn sensitive_key(key: &str) -> bool {
    let k = key.to_ascii_lowercase().replace('-', "_");
    k.ends_with("_key") || k.starts_with("key_")
        || SENSITIVE_KEYS.iter().any(|s| k == *s || k.ends_with(&format!("_{s}")) || k.starts_with(&format!("{s}_")))
}

/// Redact one JSON value. Strings go through [`redact_plain`]; keys that name a credential lose their value.
pub fn value(v: &Value) -> Value {
    match v {
        Value::String(s) => Value::String(redact_plain(s)),
        Value::Array(items) => Value::Array(items.iter().map(value).collect()),
        Value::Object(map) => Value::Object(object(map)),
        other => other.clone(),
    }
}

fn object(map: &Map<String, Value>) -> Map<String, Value> {
    let mut out = Map::new();
    for (k, v) in map {
        if sensitive_key(k) {
            out.insert(k.clone(), Value::String("[REDACTED]".into()));
        } else {
            out.insert(k.clone(), value(v));
        }
    }
    out
}

fn assignment() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| {
        Regex::new(concat!(
            r#"(?i)(?P<pre>^|[^A-Za-z0-9_])"#,
            r#"(?P<key>"[^"]*(?:password|passwd|secret|token|api[_-]?key|authorization|private[_-]?key|credentials?|cookie)[^"]*""#,
            r#"|'[^']*(?:password|passwd|secret|token|api[_-]?key|authorization|private[_-]?key|credentials?|cookie)[^']*'"#,
            r#"|(?:[A-Za-z][A-Za-z0-9]*[_-])*(?:password|passwd|secret|token|api[_-]?key|authorization|private[_-]?key|credentials?|cookie)(?:[_-][A-Za-z0-9]+)*)"#,
            r#"(?P<sep>\s*[:=]\s*)"#,
            r#"(?P<val>\[REDACTED\]|(?:Bearer|Basic)\s+[^\s,;]+|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|[^"'\s,;}{\]]+)"#,
        ))
        .unwrap()
    })
}

fn auth_scheme() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"(?i)\b(Bearer|Basic)\s+[A-Za-z0-9_\-\.=+/]{8,}").unwrap())
}

fn pem_block() -> &'static Regex {
    static R: OnceLock<Regex> = OnceLock::new();
    R.get_or_init(|| Regex::new(r"-----BEGIN [^-]*-----[\s\S]*?(?:-----END [^-]*-----|$)").unwrap())
}

fn redact_embedded_json(s: &str) -> String {
    let Some(start) = s.find('{') else { return s.to_string() };
    let Some(end) = s.rfind('}') else { return s.to_string() };
    if start >= end {
        return s.to_string();
    }
    match serde_json::from_str::<Value>(&s[start..=end]) {
        Ok(v) => format!("{}{}{}", &s[..start], value(&v), &s[end + 1..]),
        Err(_) => s.to_string(),
    }
}

fn redact_plain(s: &str) -> String {
    // The general token filter stops at whitespace, even inside a quoted assignment.
    let mut out = pem_block().replace_all(s, "[REDACTED]").into_owned();
    out = auth_scheme().replace_all(&out, "[REDACTED]").into_owned();
    out = redact_embedded_json(&out);
    let out = assignment()
        .replace_all(&out, |caps: &regex::Captures| format!("{}{}{}[REDACTED]", &caps["pre"], &caps["key"], &caps["sep"]));
    crate::util::redact_secrets(&out)
}

fn shorten(s: &str) -> String {
    if s.chars().count() <= MAX_TEXT {
        s.to_string()
    } else {
        crate::util::truncate_middle(s, MAX_TEXT)
    }
}

/// Redact the whole text, then shorten it. JSON is walked by key so quoted fields are covered.
pub fn text(s: &str) -> String {
    let cleaned = match serde_json::from_str::<Value>(s) {
        Ok(Value::String(inner)) => redact_plain(&inner),
        Ok(other) => value(&other).to_string(),
        Err(_) => redact_plain(s),
    };
    shorten(&cleaned)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_saved_preview_can_be_redacted_again_when_read() {
        let clean = text("token=private-marker");
        assert_eq!(text(&clean), clean);
    }

    #[test]
    fn keys_and_inline_secrets_are_removed() {
        let raw = json!({
            "api_key": "sk-abcdefghijklmnopqrstuvwxyz1234",
            "note": "password=supersecret99",
            "nested": {"Authorization": "Bearer abcdefghijklmnopqrstuvwxyz"},
            "ok": "the lake is calm",
        });
        let clean = value(&raw);
        let dumped = clean.to_string();
        assert!(!dumped.contains("sk-abcdefghijklmnopqrstuvwxyz1234"), "{dumped}");
        assert!(!dumped.contains("supersecret99"), "{dumped}");
        assert!(!dumped.contains("abcdefghijklmnopqrstuvwxyz"), "{dumped}");
        assert_eq!(clean["ok"], "the lake is calm");
        assert_eq!(clean["api_key"], "[REDACTED]");
    }

    #[test]
    fn json_quoted_keys_and_prefixed_env_lines_are_removed() {
        let json_secret = text(r#"{"password": "correcthorsebattery"}"#);
        assert!(!json_secret.contains("correcthorsebattery"), "{json_secret}");
        let arg = text(r#"{"path":"note.txt","password":"argsecretvalue"}"#);
        assert!(!arg.contains("argsecretvalue"), "{arg}");
        for line in ["DB_PASSWORD: hunter2hunter2", "DB_PASSWORD=hunter2hunter2", "API_SECRET=hunter2hunter2", "AUTH_TOKEN: hunter2hunter2", "PRIVATE_KEY=hunter2hunter2"] {
            let clean = text(line);
            assert!(!clean.contains("hunter2hunter2"), "{line} -> {clean}");
        }
        assert_eq!(text("the lake is calm"), "the lake is calm");
    }

    #[test]
    fn bearer_quoted_spaces_and_single_quoted_keys_are_removed() {
        let bearer = text("Authorization: Bearer abcdefghijklmnopqrstuvwxyz");
        assert!(!bearer.contains("abcdefghijklmnopqrstuvwxyz"), "{bearer}");
        let basic = text("Authorization: Basic dXNlcjpzZWNyZXQ=");
        assert!(!basic.contains("dXNlcjpzZWNyZXQ="), "{basic}");
        let spaced = text(r#"DB_PASSWORD="correct horse battery""#);
        assert!(!spaced.contains("correct horse battery") && !spaced.contains("horse battery"), "{spaced}");
        let single = text("{'token': 'errorsecretvalue'}");
        assert!(!single.contains("errorsecretvalue"), "{single}");
        let pem = text("-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA0secretpemmaterial\n");
        assert!(!pem.contains("secretpemmaterial"), "{pem}");
        let cookie = text(r#"{"cookie": "sid=abc def ghi"}"#);
        assert!(!cookie.contains("sid=abc def ghi") && !cookie.contains("abc def ghi"), "{cookie}");
    }
}

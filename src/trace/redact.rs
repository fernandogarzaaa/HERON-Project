//! Redact secrets at the trace boundary, before anything is stored or exported.

use serde_json::{Map, Value};

/// Field names whose values are never kept, even when the text does not look like a known key.
const SENSITIVE_KEYS: &[&str] = &[
    "password", "passwd", "secret", "token", "api_key", "apikey", "api-key", "authorization",
    "auth", "credential", "credentials", "cookie", "set-cookie", "private_key", "access_token",
    "refresh_token", "client_secret", "session_token", "x-heron-token", "bearer",
];

const MAX_TEXT: usize = 4_000;

fn sensitive_key(key: &str) -> bool {
    let k = key.to_ascii_lowercase();
    SENSITIVE_KEYS.iter().any(|s| k == *s || k.ends_with(&format!("_{s}")) || k.ends_with(&format!("-{s}")))
}

/// Redact one JSON value. Strings go through [`crate::util::redact_secrets`]; keys that name a
/// credential lose their value entirely.
pub fn value(v: &Value) -> Value {
    match v {
        Value::String(s) => Value::String(text(s)),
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

/// Redact and shorten text that will be stored on a span or a step.
pub fn text(s: &str) -> String {
    let cleaned = crate::util::redact_secrets(s);
    if cleaned.chars().count() <= MAX_TEXT {
        cleaned
    } else {
        crate::util::truncate_middle(&cleaned, MAX_TEXT)
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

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
}

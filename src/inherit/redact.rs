//! Hide credentials in session text before it is listed, quoted, or saved.
//!
//! The shared helper already covers common key shapes. Session files also
//! carry JWTs, payment keys, chat-bot tokens, and `.env` lines, so those
//! are removed here as well.

use regex::Regex;
use std::sync::OnceLock;

fn extra() -> &'static [Regex] {
    static P: OnceLock<Vec<Regex>> = OnceLock::new();
    P.get_or_init(|| {
        [
            r"eyJ[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}\.[A-Za-z0-9_\-]{10,}",
            r"sk_(?:live|test)_[A-Za-z0-9]{16,}",
            r"rk_(?:live|test)_[A-Za-z0-9]{16,}",
            r"xai-[A-Za-z0-9]{20,}",
            r"xox[baprs]-[A-Za-z0-9\-]{10,}",
            r"(?i)authorization\s*:\s*basic\s+[A-Za-z0-9+/=]{8,}",
            r"(?i)[a-z][a-z0-9+.\-]*://[^/\s:]+:[^/\s@]+@",
            r#"(?i)(?:^|[\s"'])(?:export\s+)?[A-Z][A-Z0-9_]*(?:KEY|TOKEN|SECRET|PASSWORD|PASSWD|CREDENTIAL)[A-Z0-9_]*\s*=\s*\S+"#,
        ]
        .iter()
        .map(|p| Regex::new(p).unwrap())
        .collect()
    })
}

/// Replace anything that looks like a credential with `[REDACTED]`.
pub fn text(s: &str) -> String {
    let mut out = crate::util::redact_secrets(s);
    for re in extra() {
        out = re.replace_all(&out, "[REDACTED]").into_owned();
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn common_session_secrets_are_removed() {
        let stripe = format!("stripe {}{}", "sk_", "live_abcdefghijklmnopqrstuvwxyz");
        let aws = format!("AWS {}{}", "AKIA", "IOSFODNN7EXAMPLE");
        let samples = [
            "use sk-abcdefghijklmnopqrstuvwxyz1234 please".to_string(),
            "Authorization: Bearer abcdefghijklmnopqrstuvwxyz".to_string(),
            "token eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.abc123signaturexx".to_string(),
            stripe,
            "xai-abcdefghijklmnopqrstuvwxyz1234".to_string(),
            "slack xoxb-1234567890-abcdefghij".to_string(),
            "open https://alice:hunter2secret@example.test/path".to_string(),
            aws,
            "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA0secretpemmaterial\n-----END RSA PRIVATE KEY-----".to_string(),
            "OPENAI_API_KEY=sk-abcdefghijklmnopqrstuvwxyz1234".to_string(),
        ];
        for sample in samples {
            let clean = text(&sample);
            assert!(
                !clean.contains("abcdefghijklmnopqrstuvwxyz"),
                "{sample} -> {clean}"
            );
            assert!(!clean.contains("hunter2secret"), "{sample} -> {clean}");
            assert!(
                !clean.contains("IOSFODNN7EXAMPLE"),
                "{sample} -> {clean}"
            );
            assert!(!clean.contains("secretpemmaterial"), "{sample} -> {clean}");
            assert!(!clean.contains("xoxb-1234567890"), "{sample} -> {clean}");
        }
        assert_eq!(text("the lake is calm"), "the lake is calm");
    }

    #[test]
    fn basic_auth_is_redacted_only_in_an_authorization_header() {
        assert_eq!(text("basic authentication"), "basic authentication");
        assert_eq!(text("basic configuration"), "basic configuration");
        assert_eq!(text("basic implementation"), "basic implementation");
        assert_eq!(text("basic structure"), "basic structure");
        let header = format!("Authorization: Basic {}", "dXNlcjpwYXNz");
        let clean = text(&header);
        assert!(!clean.contains("dXNlcjpwYXNz"), "{clean}");
        let bearer = text("Authorization: Bearer abcdefghijklmnopqrstuvwxyz");
        assert!(!bearer.contains("abcdefghijklmnopqrstuvwxyz"), "{bearer}");
    }
}

//! Which files are left out because they look like they hold passwords or keys. A file is left out
//! whole: a file with one password in it often holds more that no pattern would know. When unsure,
//! leave it out. The owner sees the list and the reason.

use regex::Regex;
use std::sync::OnceLock;

pub const IN_NAME: &str = "Its name says it holds passwords or keys";
pub const IN_TEXT: &str = "It looks like it holds a password, key or recovery code";
pub const IN_PLACE: &str = "It is where passwords or keys are kept";

fn matches(cell: &'static OnceLock<Regex>, pattern: &str, text: &str) -> bool {
    cell.get_or_init(|| Regex::new(pattern).unwrap()).is_match(text)
}

/// Whether a file or folder name says it holds secrets. `name` is the path inside the chosen folder.
pub fn in_name(name: &str) -> bool {
    static NAME: OnceLock<Regex> = OnceLock::new();
    // A word of its own: `passwords-2026.xlsx` and `My Logins.txt`, not `Passwordless sign-in.md`.
    const WORDS: &str = r"(?i)(^|[^a-z])(passwords?|passcodes?|passwd|logins?|credentials?|secrets|api[ _-]?keys?|private[ _-]?keys?|(recovery|backup)[ _-]?(codes?|keys?|phrase)|seed[ _-]?phrase|2fa|1password|bitwarden|lastpass|keychain)([^a-z]|$)";
    matches(&NAME, WORDS, name)
}

/// Whether a file's text looks like it holds a secret.
pub fn in_text(text: &str) -> bool {
    static KEYS: OnceLock<Regex> = OnceLock::new();
    static SAID: OnceLock<Regex> = OnceLock::new();
    static PHRASE: OnceLock<Regex> = OnceLock::new();
    static CARD: OnceLock<Regex> = OnceLock::new();
    crate::util::redact_secrets(text) != text
        || matches(&KEYS, r"-----BEGIN [A-Z ]*PRIVATE KEY|\b(sk|rk)_live_[A-Za-z0-9]{16,}|\bglpat-[A-Za-z0-9_-]{16,}|\bnpm_[A-Za-z0-9]{30,}|\beyJ[A-Za-z0-9_-]{15,}\.eyJ[A-Za-z0-9_-]{15,}\.|\botpauth://|://[^\s/:@]+:[^\s/:@]+@", text)
        // "Password: hunter2", "PIN = 4821", "wifi password is Heron-2026".
        || matches(&SAID, r#"(?im)(?:\b|_)(password|passwd|pwd|passcode|passphrase|pin)( code)?["']?\s*(:|=|\||\bis\b)\s*["'`]?[^\s"'`|]*[0-9!@#$%^&*][^\s"'`|]*"#, text)
        || text.lines().any(is_password_table)
        || matches(&PHRASE, r"(?i)\b(seed|recovery|secret|mnemonic)( recovery)? phrase\b[^a-z]{1,20}([a-z]{3,8}[\s,]+(\d+[.)]?\s*)?){11}[a-z]{3,8}\b", text)
        || matches(&CARD, r"(?i)\b(cvv|cvc|security code)2?\s*[:=|]?\s*\d{3,4}\b", text)
}

/// Whether a line is the top of an exported password list: a table with a column for passwords and
/// one for what they open.
fn is_password_table(line: &str) -> bool {
    static PASSWORD: OnceLock<Regex> = OnceLock::new();
    static OPENS: OnceLock<Regex> = OnceLock::new();
    let cells = || line.split([',', ';', '|', '\t']).map(|c| c.trim().trim_matches('"'));
    cells().any(|c| matches(&PASSWORD, r"(?i)^(login[ _]|user[ _])?pass(word|code)s?$", c))
        && cells().any(|c| matches(&OPENS, r"(?i)^((login|web)[ _]?)?(user ?name|user|login|url|uri|site|website|account|service|e-?mail|name|title)$", c))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn files_that_hold_secrets_are_known_by_name_and_by_text() {
        for name in ["passwords.xlsx", "Home/My Logins.txt", "recovery codes.pdf", "API_keys.md", "wallet seed-phrase.txt", "secrets/plan.md", "Bitwarden export.csv"] {
            assert!(in_name(name), "{name}");
        }
        for name in ["Passwordless sign-in.md", "Secretary duties.docx", "Lease 2026.pdf", "secret-santa.md", "Blogins.txt"] {
            assert!(!in_name(name), "{name}");
        }
        for text in [
            "The wifi password is Heron-2026",
            "Card PIN: 4821",
            "Login\nuser: ana\npassword: tea4two",
            "name,url,username,password\nBank,https://bank.example,ana,x",
            "Site | Email | Password",
            "folder,name,login_uri,login_username,login_password",
            "Recovery phrase: apple river stone cloud table green house light paper music ocean tiger",
            "key eyJhbGciOiJIUzI1NiIsInR5.eyJzdWIiOiIxMjM0NTY3ODkw.abc",
            "postgres://ana:tea@db.example/shop",
            "DB_PASSWORD='two words here'",
            "4111 1111 1111 1111 exp 04/29 CVV 123",
            "-----BEGIN OPENSSH PRIVATE KEY-----\nabc",
        ] {
            assert!(in_text(text), "{text}");
        }
        for text in [
            "You can change your password in Settings, then sign in with your email.",
            "The rent is 1,450 euros a month. Pin the note to the board.",
            "The recovery phrase in physiotherapy lasts several weeks and needs patience, regular rest and careful daily movement",
            "Contact: ana@example.com, https://example.com/plan",
            "Invoice 2026-114, total 312.40, due 15 January",
            "The secret: 'twas the cook's idea all along",
        ] {
            assert!(!in_text(text), "{text}");
        }
    }
}

//! Field rules and vault parsing for filling a login from the macOS Keychain or the 1Password CLI.
//!
//! The model names a saved login id (see [`crate::login_broker`]). It never sends the secret and
//! never names a vault item. The secret is read on this computer, typed into the page, and
//! stripped from anything handed back.

use crate::login_broker::{Secret, VaultItem, VaultLogin};
use serde_json::Value;
use zeroize::Zeroizing;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LoginField {
    Username,
    Password,
}

/// A vault command. The secret is not one of the arguments.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VaultCommand {
    pub program: &'static str,
    pub args: Vec<String>,
}

pub fn check_account(raw: &str) -> Result<String, &'static str> {
    let name = raw.trim();
    if name.is_empty() || name.chars().count() > 80 || name.starts_with('-') || name.chars().any(|c| c.is_control() || c == '"' || c == '\'') {
        return Err("The account name must be a short label without quotes or control characters.");
    }
    Ok(name.to_string())
}

/// A label safe to show. A rejected account is not echoed, in case it was a secret.
pub fn account_label(raw: &str) -> String {
    check_account(raw).unwrap_or_else(|_| "saved login".into())
}

pub fn login_field(raw: Option<&str>) -> Result<LoginField, &'static str> {
    match raw.unwrap_or("password") {
        "password" => Ok(LoginField::Password),
        "username" => Ok(LoginField::Username),
        _ => Err("field must be username or password."),
    }
}

/// The model must not send the secret as an argument. The value is not repeated.
pub fn reject_secret_args(args: &Value) -> Result<(), &'static str> {
    for key in ["password", "secret", "text", "value", "passwd"] {
        if args.get(key).map(|v| !v.is_null()).unwrap_or(false) {
            return Err("Don't put the secret in the request. Name the saved login and Heron reads it from the Keychain or 1Password.");
        }
    }
    Ok(())
}

/// Why this field must not be typed from the conversation, if it must not.
pub fn typing_block(kind: &str, auto: &str) -> Option<&'static str> {
    let auto = auto.trim();
    if auto.to_ascii_lowercase().starts_with("cc-") {
        return Some("Card fields are never filled. Heron stops before payment and the owner pays.");
    }
    if kind == "password field" || auto.eq_ignore_ascii_case("current-password") || auto.eq_ignore_ascii_case("new-password") {
        return Some("A password is not typed from the conversation. Use browser_sign_in so the secret stays out of the chat.");
    }
    None
}

/// A control whose label is a purchase. The match only tightens the click to "always ask".
pub fn is_purchase(label: &str) -> bool {
    let lower = label.to_ascii_lowercase();
    if ["place order", "complete order", "confirm payment"].iter().any(|phrase| lower.contains(phrase)) {
        return true;
    }
    lower.split(|c: char| !c.is_ascii_alphanumeric()).any(|word| matches!(word, "buy" | "pay" | "purchase" | "checkout" | "subscribe"))
}

/// Whether `browser_fill_login` may use this field.
pub fn fill_allowed(kind: &str, auto: &str, field: LoginField) -> Result<(), &'static str> {
    if auto.trim().to_ascii_lowercase().starts_with("cc-") {
        return Err("Card fields are never filled. Heron stops before payment and the owner pays.");
    }
    if auto.split_whitespace().any(|t| t.eq_ignore_ascii_case("new-password")) {
        return Err("That field is for choosing a new password, not for signing in.");
    }
    match field {
        LoginField::Password if kind == "password field" || auto.eq_ignore_ascii_case("current-password") => Ok(()),
        LoginField::Password => Err("That item is not a password field."),
        LoginField::Username if kind == "field" && typing_block(kind, auto).is_none() => Ok(()),
        LoginField::Username => Err("That item is not a username field."),
    }
}

/// The command that reads one registry item. Every name is checked, and none is the secret.
pub fn vault_command(item: &VaultItem) -> Result<VaultCommand, &'static str> {
    match item {
        VaultItem::Keychain { service, account } => {
            let mut args = vec!["find-generic-password".to_string(), "-s".into(), check_account(service)?];
            if let Some(account) = account {
                args.extend(["-a".to_string(), check_account(account)?]);
            }
            args.push("-g".into());
            Ok(VaultCommand { program: "/usr/bin/security", args })
        }
        VaultItem::OnePassword { item, vault } => {
            let mut args = vec!["item".to_string(), "get".into(), check_account(item)?];
            if let Some(vault) = vault {
                args.extend(["--vault".to_string(), check_account(vault)?]);
            }
            args.extend(["--format".to_string(), "json".into()]);
            Ok(VaultCommand { program: "op", args })
        }
        VaultItem::Heron { .. } => Err("Heron's own vault is not read with a command."),
    }
}

fn login(username: String, password: String) -> Option<VaultLogin> {
    let (username, password) = (Secret::new(username), Secret::new(password));
    if password.is_empty() { None } else { Some(VaultLogin { username, password }) }
}

/// `security -g` writes the password and account on its standard error.
pub fn parse_keychain(stderr: &str) -> Option<VaultLogin> {
    let password = quoted_after(stderr, "password:")?;
    let username = quoted_after(stderr, "\"acct\"<blob>=").unwrap_or_default();
    login(username, password)
}

/// `op item get --format json`.
pub fn parse_onepassword(stdout: &str) -> Option<VaultLogin> {
    let value: Value = serde_json::from_str(stdout).ok()?;
    let fields = value.get("fields")?.as_array()?;
    let mut username = Zeroizing::new(String::new());
    let mut password = Zeroizing::new(String::new());
    for field in fields {
        let purpose = field.get("purpose").and_then(|v| v.as_str()).unwrap_or("");
        let label = field.get("label").and_then(|v| v.as_str()).unwrap_or("");
        let id = field.get("id").and_then(|v| v.as_str()).unwrap_or("");
        let got = field.get("value").and_then(|v| v.as_str()).unwrap_or("");
        if got.is_empty() {
            continue;
        }
        if purpose.eq_ignore_ascii_case("PASSWORD") || label.eq_ignore_ascii_case("password") || id.eq_ignore_ascii_case("password") {
            *password = got.to_string();
        } else if purpose.eq_ignore_ascii_case("USERNAME") || label.eq_ignore_ascii_case("username") || id.eq_ignore_ascii_case("username") {
            *username = got.to_string();
        }
    }
    login(std::mem::take(&mut *username), std::mem::take(&mut *password))
}

fn quoted_after(text: &str, marker: &str) -> Option<String> {
    let rest = text.split(marker).nth(1)?.trim_start();
    let rest = rest.strip_prefix('"')?;
    let mut out = String::new();
    let mut chars = rest.chars();
    while let Some(c) = chars.next() {
        if c == '\\' {
            if let Some(n) = chars.next() {
                out.push(n);
            }
            continue;
        }
        if c == '"' {
            return Some(out);
        }
        out.push(c);
    }
    None
}

/// Remove the secret from text that might be shown to the model.
pub fn redact(text: &str, secret: &str) -> String {
    if secret.is_empty() {
        return text.to_string();
    }
    text.replace(secret, "[redacted]")
}

pub fn field_name(field: LoginField) -> &'static str {
    match field {
        LoginField::Password => "password",
        LoginField::Username => "username",
    }
}

pub fn filled_note(label: &str, site: &str, field: LoginField, page: &str, secret: &str) -> String {
    format!("Filled the {} for {label} on {site} from this computer. The secret is not in this reply.\n{}", field_name(field), redact(page, secret))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const SECRET: &str = "s3cret-from-the-vault";

    #[test]
    fn the_vault_command_does_not_carry_the_secret() {
        let account = "example.com";
        let keychain = VaultItem::Keychain { service: account.into(), account: Some("ada".into()) };
        let op = VaultItem::OnePassword { item: account.into(), vault: Some("Work".into()) };
        for command in [vault_command(&keychain).unwrap(), vault_command(&op).unwrap()] {
            assert!(!command.args.iter().any(|a| a.contains(SECRET)), "{command:?}");
            assert_eq!(command.args.iter().filter(|a| a.as_str() == account).count(), 1);
        }
        assert_eq!(vault_command(&keychain).unwrap().args, ["find-generic-password", "-s", "example.com", "-a", "ada", "-g"]);
        assert!(vault_command(&VaultItem::Keychain { service: "secret\nline".into(), account: None }).is_err());
        assert!(vault_command(&VaultItem::OnePassword { item: "-leading".into(), vault: None }).is_err());
        assert!(vault_command(&VaultItem::Keychain { service: "ok".into(), account: Some("-a".into()) }).is_err());
        assert_eq!(account_label("secret\nline"), "saved login");
    }

    #[test]
    fn parsers_find_the_login_and_redact_hides_it() {
        let keychain = format!("\"acct\"<blob>=\"ada@example.com\"\npassword: \"{SECRET}\"");
        let login = parse_keychain(&keychain).unwrap();
        assert_eq!(login.username.expose(), "ada@example.com");
        assert_eq!(login.password.expose(), SECRET);
        let op = json!({"fields": [
            {"purpose": "USERNAME", "value": "ada@example.com"},
            {"purpose": "PASSWORD", "value": SECRET}
        ]});
        let other = parse_onepassword(&op.to_string()).unwrap();
        assert_eq!((other.username.expose(), other.password.expose()), (login.username.expose(), login.password.expose()));
        assert!(parse_keychain("password: \"\"").is_none());
        let page = format!("Welcome back. The field shows {SECRET} now.");
        let note = filled_note("Work", "https://example.com", LoginField::Password, &page, SECRET);
        assert!(!note.contains(SECRET));
        assert!(note.contains("[redacted]"));
        assert!(note.contains("not in this reply"));
    }

    #[test]
    fn a_secret_argument_is_refused_without_being_repeated() {
        let args = json!({"id": 2, "account": "example.com", "password": SECRET});
        let err = reject_secret_args(&args).unwrap_err();
        assert!(!err.contains(SECRET));
        assert!(reject_secret_args(&json!({"id": 2, "account": "example.com"})).is_ok());
    }

    #[test]
    fn card_fields_are_never_filled_and_passwords_are_not_typed_from_chat() {
        assert!(typing_block("field", "cc-number").unwrap().contains("never filled"));
        assert!(typing_block("password field", "").unwrap().contains("not typed from the conversation"));
        assert!(typing_block("field", "").is_none());
        assert!(fill_allowed("field", "cc-name", LoginField::Username).is_err());
        assert!(fill_allowed("password field", "", LoginField::Password).is_ok());
        assert!(fill_allowed("field", "", LoginField::Username).is_ok());
        assert!(fill_allowed("link", "", LoginField::Password).is_err());
    }

    #[test]
    fn a_purchase_control_is_recognised_and_a_lookalike_is_not() {
        assert!(is_purchase("Buy now"));
        assert!(is_purchase("Pay"));
        assert!(is_purchase("Place order"));
        assert!(is_purchase("Subscribe"));
        assert!(!is_purchase("Docs"));
        assert!(!is_purchase("PayPal"));
        assert!(!is_purchase("buyer notes"));
    }
}

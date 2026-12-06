//! Fill a login from the macOS Keychain or the 1Password CLI.
//!
//! The model names an account. It never sends the secret. The secret is read
//! on this computer, typed into the page, and stripped from anything handed back.

use serde_json::Value;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LoginField {
    Username,
    Password,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Login {
    pub username: String,
    pub password: String,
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
            return Err("Don't put the secret in the request. Name the account and Heron reads it from the Keychain or 1Password.");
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
        return Some("A password is not typed from the conversation. Use browser_fill_login so the secret stays out of the chat.");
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
    match field {
        LoginField::Password if kind == "password field" || auto.eq_ignore_ascii_case("current-password") || auto.eq_ignore_ascii_case("new-password") => Ok(()),
        LoginField::Password => Err("That item is not a password field."),
        LoginField::Username if kind == "field" && typing_block(kind, auto).is_none() => Ok(()),
        LoginField::Username => Err("That item is not a username field."),
    }
}

pub fn keychain_command(account: &str) -> Result<VaultCommand, &'static str> {
    let account = check_account(account)?;
    Ok(VaultCommand { program: "/usr/bin/security", args: vec!["find-generic-password".into(), "-s".into(), account, "-g".into()] })
}

pub fn onepassword_command(account: &str) -> Result<VaultCommand, &'static str> {
    let account = check_account(account)?;
    Ok(VaultCommand { program: "op", args: vec!["item".into(), "get".into(), account, "--format".into(), "json".into()] })
}

/// `security -g` writes the password and account on its standard error.
pub fn parse_keychain(stderr: &str) -> Option<Login> {
    let password = quoted_after(stderr, "password:")?;
    let username = quoted_after(stderr, "\"acct\"<blob>=").unwrap_or_default();
    if password.is_empty() { None } else { Some(Login { username, password }) }
}

/// `op item get --format json`.
pub fn parse_onepassword(stdout: &str) -> Option<Login> {
    let value: Value = serde_json::from_str(stdout).ok()?;
    let fields = value.get("fields")?.as_array()?;
    let mut username = String::new();
    let mut password = String::new();
    for field in fields {
        let purpose = field.get("purpose").and_then(|v| v.as_str()).unwrap_or("");
        let label = field.get("label").and_then(|v| v.as_str()).unwrap_or("");
        let id = field.get("id").and_then(|v| v.as_str()).unwrap_or("");
        let got = field.get("value").and_then(|v| v.as_str()).unwrap_or("");
        if got.is_empty() {
            continue;
        }
        if purpose.eq_ignore_ascii_case("PASSWORD") || label.eq_ignore_ascii_case("password") || id.eq_ignore_ascii_case("password") {
            password = got.to_string();
        } else if purpose.eq_ignore_ascii_case("USERNAME") || label.eq_ignore_ascii_case("username") || id.eq_ignore_ascii_case("username") {
            username = got.to_string();
        }
    }
    if password.is_empty() { None } else { Some(Login { username, password }) }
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

pub fn value_for(login: &Login, field: LoginField) -> Result<&str, &'static str> {
    match field {
        LoginField::Password => Ok(login.password.as_str()),
        LoginField::Username if !login.username.is_empty() => Ok(login.username.as_str()),
        LoginField::Username => Err("That login has no username."),
    }
}

/// Remove the secret from text that might be shown to the model.
pub fn redact(text: &str, secret: &str) -> String {
    if secret.is_empty() {
        return text.to_string();
    }
    text.replace(secret, "[redacted]")
}

pub fn filled_note(account: &str, field: LoginField, page: &str, secret: &str) -> String {
    let which = match field {
        LoginField::Password => "password",
        LoginField::Username => "username",
    };
    format!("Filled the {which} for {account} from this computer. The secret is not in this reply.\n{}", redact(page, secret))
}

/// Read a login. Tests supply one. A release build tries the Keychain, then 1Password.
pub fn read_login(account: &str) -> Result<Login, String> {
    let account = check_account(account).map_err(|e| e.to_string())?;
    #[cfg(test)]
    {
        let _ = account;
        Err("no login is set for this test".into())
    }
    #[cfg(not(test))]
    {
        if let Some(login) = read_command(&keychain_command(&account)?, true) {
            return Ok(login);
        }
        if let Some(login) = read_command(&onepassword_command(&account)?, false) {
            return Ok(login);
        }
        Err("No saved login for that account in the Keychain or 1Password. Nothing was typed.".into())
    }
}

#[cfg(not(test))]
fn read_command(command: &VaultCommand, keychain: bool) -> Option<Login> {
    let output = std::process::Command::new(command.program).args(&command.args).stdin(std::process::Stdio::null()).stdout(std::process::Stdio::piped()).stderr(std::process::Stdio::piped()).output().ok()?;
    if !output.status.success() && keychain {
        return None;
    }
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    if keychain { parse_keychain(&stderr) } else { parse_onepassword(&stdout) }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    const SECRET: &str = "s3cret-from-the-vault";

    #[test]
    fn the_vault_command_does_not_carry_the_secret() {
        let account = "example.com";
        for command in [keychain_command(account).unwrap(), onepassword_command(account).unwrap()] {
            assert!(!command.args.iter().any(|a| a.contains(SECRET)), "{command:?}");
            assert_eq!(command.args.iter().filter(|a| a.as_str() == account).count(), 1);
        }
        assert!(keychain_command("secret\nline").is_err());
        assert!(keychain_command("-leading").is_err());
        assert_eq!(account_label("secret\nline"), "saved login");
    }

    #[test]
    fn parsers_find_the_login_and_redact_hides_it() {
        let keychain = format!("\"acct\"<blob>=\"ada@example.com\"\npassword: \"{SECRET}\"");
        let login = parse_keychain(&keychain).unwrap();
        assert_eq!(login.username, "ada@example.com");
        assert_eq!(login.password, SECRET);
        let op = json!({"fields": [
            {"purpose": "USERNAME", "value": "ada@example.com"},
            {"purpose": "PASSWORD", "value": SECRET}
        ]});
        assert_eq!(parse_onepassword(&op.to_string()).unwrap(), login);
        let page = format!("Welcome back. The field shows {SECRET} now.");
        let note = filled_note("example.com", LoginField::Password, &page, SECRET);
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

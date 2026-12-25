//! Pixel actions inside a guest. The effect is what the policy sees.
//! Unknown actions are privileged, so they ask in every mode.

use crate::permissions::Effect;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};

#[derive(Clone, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
pub struct GuiAction {
    pub action: String,
    #[serde(default)]
    pub x: i64,
    #[serde(default)]
    pub y: i64,
    #[serde(default)]
    pub dx: i64,
    #[serde(default)]
    pub dy: i64,
    #[serde(default)]
    pub text: String,
    #[serde(default)]
    pub key: String,
    #[serde(default)]
    pub url: String,
    #[serde(default)]
    pub browser_id: String,
}

impl GuiAction {
    pub fn effect(&self) -> Effect {
        match self.action.as_str() {
            "screenshot" => Effect::LocalRead,
            "launch_browser" => Effect::NetworkEgress,
            "type_text" if names_secret(&self.text) => Effect::SensitiveWrite,
            "type_text" if self.text.contains(['\n', '\r']) => Effect::Privileged,
            "key_press" if high_key(&self.key) => Effect::Privileged,
            "click" | "double_click" | "type_text" | "key_press" | "scroll" => Effect::ProcessExec,
            _ => Effect::Privileged,
        }
    }

    pub fn validate(&self) -> Result<()> {
        match self.action.as_str() {
            "screenshot" => Ok(()),
            "click" | "double_click" => point(self.x, self.y),
            "scroll" => {
                if self.dx == 0 && self.dy == 0 {
                    bail!("scroll needs a distance");
                }
                if !(-100..=100).contains(&self.dx) || !(-100..=100).contains(&self.dy) {
                    bail!("scroll distance is out of range");
                }
                Ok(())
            }
            "type_text" => {
                if self.text.is_empty() || self.text.chars().count() > 4000 {
                    bail!("typed text must be 1 to 4000 characters");
                }
                Ok(())
            }
            "key_press" => {
                if self.key.is_empty()
                    || self.key.len() > 32
                    || !self
                        .key
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'+' | b'-'))
                {
                    bail!("that key is not allowed");
                }
                Ok(())
            }
            "launch_browser" => {
                check_url(&self.url)?;
                let id = if self.browser_id.is_empty() {
                    "default"
                } else {
                    self.browser_id.as_str()
                };
                if !(1..=64).contains(&id.len())
                    || !id
                        .bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
                {
                    bail!("browser id is not allowed");
                }
                Ok(())
            }
            _ => bail!("unknown gui action"),
        }
    }

    pub fn summary(&self) -> String {
        match self.action.as_str() {
            "click" => format!("click {},{}", self.x, self.y),
            "double_click" => format!("double click {},{}", self.x, self.y),
            "scroll" => format!("scroll {},{}", self.dx, self.dy),
            "type_text" => format!("type {}", truncate(&self.text)),
            "key_press" => format!("key {}", self.key),
            "launch_browser" => format!(
                "browser {} {}",
                if self.browser_id.is_empty() {
                    "default"
                } else {
                    &self.browser_id
                },
                self.url
            ),
            "screenshot" => "screenshot".into(),
            other => format!("gui {other}"),
        }
    }
}

pub fn check_url(url: &str) -> Result<()> {
    if url.len() > 2000 || url.contains(['\n', '\r', ' ']) {
        bail!("that url is not allowed");
    }
    let Some(rest) = url
        .strip_prefix("https://")
        .or_else(|| url.strip_prefix("http://"))
    else {
        bail!("only http and https urls can be opened in the guest");
    };
    if rest.is_empty() || rest.contains('@') {
        bail!("that url is not allowed");
    }
    Ok(())
}

fn point(x: i64, y: i64) -> Result<()> {
    if (0..=10_000).contains(&x) && (0..=10_000).contains(&y) {
        Ok(())
    } else {
        bail!("that point is outside the guest display");
    }
}

/// Keys that send, close or quit. The guest takes chords as `ctrl+w`; a dash is read the same way.
fn high_key(key: &str) -> bool {
    let key = key.trim().to_ascii_lowercase();
    let parts: Vec<&str> = key.split(['+', '-']).map(str::trim).filter(|p| !p.is_empty()).collect();
    let Some((last, held)) = parts.split_last() else { return true };
    let holds = |names: &[&str]| held.iter().any(|h| names.contains(&h.trim_end_matches("_l").trim_end_matches("_r")));
    let command = ["super", "meta", "command", "cmd"];
    matches!(*last, "return" | "enter" | "kp_enter" | "linefeed")
        || command.contains(&last.trim_end_matches("_l").trim_end_matches("_r"))
        || holds(&command)
        // In a terminal Ctrl-M and Ctrl-J are Return, and Ctrl-D ends the program.
        || (holds(&["ctrl", "control"]) && matches!(*last, "w" | "q" | "m" | "j" | "d"))
        || (holds(&["alt"]) && *last == "f4")
}

fn names_secret(text: &str) -> bool {
    let lower = text.to_ascii_lowercase();
    [
        ".ssh",
        "keychain",
        ".env",
        "id_rsa",
        "id_ed25519",
        "credentials",
        ".pem",
        "secret",
    ]
    .iter()
    .any(|n| lower.contains(n))
}

fn truncate(text: &str) -> String {
    let mut short: String = text.chars().take(80).collect();
    if text.chars().count() > 80 {
        short.push('…');
    }
    short
}

#[cfg(test)]
mod tests {
    use super::*;

    fn action(name: &str) -> GuiAction {
        GuiAction {
            action: name.into(),
            x: 1,
            y: 2,
            text: "hi".into(),
            key: "a".into(),
            url: "https://example.com".into(),
            browser_id: "one".into(),
            ..GuiAction::default()
        }
    }

    #[test]
    fn effects_match_the_action_and_unknown_actions_are_privileged() {
        assert_eq!(action("screenshot").effect(), Effect::LocalRead);
        assert_eq!(action("click").effect(), Effect::ProcessExec);
        assert_eq!(action("double_click").effect(), Effect::ProcessExec);
        assert_eq!(action("scroll").effect(), Effect::ProcessExec);
        assert_eq!(action("launch_browser").effect(), Effect::NetworkEgress);
        assert_eq!(action("nope").effect(), Effect::Privileged);
        let mut typed = action("type_text");
        assert_eq!(typed.effect(), Effect::ProcessExec);
        typed.text = "line\nbreak".into();
        assert_eq!(typed.effect(), Effect::Privileged);
        typed.text = "cat ~/.ssh/id_rsa".into();
        assert_eq!(typed.effect(), Effect::SensitiveWrite);
        let mut key = action("key_press");
        key.key = "Return".into();
        assert_eq!(key.effect(), Effect::Privileged);
        assert!(key.effect().high());
        for high in ["ctrl+w", "ctrl-q", "Control_L+w", "alt+F4", "shift+Return", "ctrl+KP_Enter", "super", "Super_L", "command-q", "ctrl+m", ""] {
            key.key = high.into();
            assert_eq!(key.effect(), Effect::Privileged, "{high}");
        }
        for plain in ["a", "Tab", "ctrl+c", "shift+Left", "minus", "F4"] {
            key.key = plain.into();
            assert_eq!(key.effect(), Effect::ProcessExec, "{plain}");
        }
    }

    #[test]
    fn urls_and_points_fail_closed() {
        assert!(check_url("https://example.com/a").is_ok());
        assert!(check_url("http://127.0.0.1/").is_ok());
        for bad in [
            "javascript:alert(1)",
            "file:///etc/passwd",
            "https://user:pw@example.com",
            "https://example.com/a b",
            "data:text/html,hi",
            "",
        ] {
            assert!(check_url(bad).is_err(), "{bad}");
        }
        assert!(action("click").validate().is_ok());
        let mut off = action("click");
        off.x = -1;
        assert!(off.validate().is_err());
        off.x = 10_001;
        assert!(off.validate().is_err());
        assert!(action("launch_browser").validate().is_ok());
        let mut script = action("launch_browser");
        script.url = "javascript:alert(1)".into();
        assert!(script.validate().is_err());
    }
}

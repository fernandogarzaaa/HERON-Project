//! Computer use: Heron may operate another app only with the owner's approval.
//!
//! A permit names the goal and the apps. It does not waive an ask. Once outside content is in
//! the conversation, every click, keystroke, scroll and app open asks, in every mode. An
//! irreversible action asks even before that. Browsers, mail, messages, Finder, Terminal,
//! password managers and Heron itself are refused, and no approval lifts that. Password and
//! payment fields are never typed into.
//!
//! This module is the gate. It does not post input or read the screen. The Mac app is the only
//! place that may do that, and only after this gate has allowed the action.

use crate::permissions::Effect;

pub mod bridge;
pub mod eve;
pub mod routes;
pub mod tools;

/// What the model asked to do on the desktop.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Action {
    Click {
        element: i64,
    },
    RightClick {
        element: i64,
    },
    Type {
        element: i64,
        text: String,
    },
    Key {
        keys: String,
    },
    Scroll {
        element: i64,
        direction: String,
        amount: i64,
    },
    OpenApp {
        bundle_id: String,
    },
    Observe,
    Stop,
}

/// One element from an observation. The driver fills this in; the gate only classifies it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UiElement {
    pub n: i64,
    pub role: String,
    pub label: String,
    pub subrole: String,
    pub value: String,
}

/// Why an action does not run. The model is told the sentence, not the name.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    NoPermit,
    AppDenied,
    AppNotInPermit,
    SecureField,
    UnknownTarget,
    CardNumber,
    TypingNotAllowed,
}

impl Refusal {
    pub fn sentence(self) -> &'static str {
        match self {
            Self::NoPermit => "There is no live driving permit. Ask for one with computer_start.",
            Self::AppDenied => "Heron never operates that app.",
            Self::AppNotInPermit => "That app isn't in the permit.",
            Self::SecureField => "That is a password or payment field. Heron never types there.",
            Self::UnknownTarget => "Heron types only into an element it has seen: observe the window and give the field's number.",
            Self::CardNumber => "That text looks like a card number. Heron won't type it.",
            Self::TypingNotAllowed => "This permit doesn't allow typing.",
        }
    }
}

/// The apps a permit may name, and whether it may type.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Permit {
    pub apps: Vec<String>,
    pub allow_typing: bool,
}

const DENIED_PREFIXES: &[&str] = &["com.jetbrains."];

const DENIED: &[&str] = &[
    "app.heron.desktop",
    "com.apple.systempreferences",
    "com.apple.SystemSettings",
    "com.apple.keychainaccess",
    "com.apple.Passwords",
    "com.apple.SecurityAgent",
    "com.apple.loginwindow",
    "com.1password.1password",
    "com.agilebits.onepassword7",
    "com.bitwarden.desktop",
    "com.lastpass.LastPass",
    "com.dashlane.dashlanephonefinal",
    "org.keepassxc.keepassxc",
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "dev.warp.Warp-Stable",
    "net.kovidgoyal.kitty",
    "com.mitchellh.ghostty",
    "org.alacritty",
    "com.github.wez.wezterm",
    "com.apple.ScriptEditor2",
    "com.apple.Automator",
    "com.apple.shortcuts",
    "com.microsoft.VSCode",
    "com.todesktop.230313mzl4w4u92",
    "dev.zed.Zed",
    "com.apple.dt.Xcode",
    "com.apple.ScreenSharing",
    "com.teamviewer.TeamViewer",
    "com.anydesk.anydeskosx",
    "com.apple.finder",
    "com.apple.mail",
    "com.apple.MobileSMS",
    "com.tinyspeck.slackmacgap",
    "net.whatsapp.WhatsApp",
    "com.microsoft.teams2",
    "ru.keepcoder.Telegram",
    "org.whispersystems.signal-desktop",
    "com.hnc.Discord",
    "com.apple.Safari",
    "com.google.Chrome",
    "com.microsoft.edgemac",
    "org.mozilla.firefox",
    "com.brave.Browser",
    "company.thebrowser.Browser",
    "com.apple.stocks",
    "com.apple.Wallet",
];

const SECURE_PHRASES: &[&str] = &[
    "password",
    "passcode",
    "pin",
    "cvv",
    "cvc",
    "card number",
    "security code",
    "iban",
    "routing number",
    "one-time code",
];

const IRREVERSIBLE_PHRASES: &[&str] = &[
    "send",
    "delete",
    "remove",
    "erase",
    "trash",
    "empty",
    "clear",
    "discard",
    "replace",
    "overwrite",
    "revert",
    "reset",
    "archive",
    "move",
    "forward",
    "export",
    "upload",
    "invite",
    "leave",
    "block",
    "approve",
    "decline",
    "buy",
    "purchase",
    "pay",
    "order",
    "checkout",
    "confirm",
    "submit",
    "transfer",
    "publish",
    "post",
    "share",
    "unshare",
    "sign",
    "accept",
    "agree",
    "subscribe",
    "unsubscribe",
    "install",
    "uninstall",
    "format",
    "don't save",
];

const PRESSABLE: &[&str] = &[
    "AXButton",
    "AXMenuItem",
    "AXMenuButton",
    "AXPopUpButton",
    "AXCheckBox",
    "AXRadioButton",
    "AXRow",
];

/// True when this bundle is one Heron must never operate.
pub fn app_denied(bundle_id: &str) -> bool {
    DENIED.contains(&bundle_id)
        || DENIED_PREFIXES
            .iter()
            .any(|prefix| bundle_id.starts_with(prefix))
}

fn spaced(text: &str) -> String {
    let mut out = String::from(" ");
    for c in text.chars() {
        if c.is_ascii_alphanumeric() || c == '\'' {
            out.push(c.to_ascii_lowercase());
        } else if !out.ends_with(' ') {
            out.push(' ');
        }
    }
    if !out.ends_with(' ') {
        out.push(' ');
    }
    out
}

fn phrase_in(hay: &str, phrases: &[&str]) -> bool {
    let hay = spaced(hay);
    phrases.iter().any(|phrase| hay.contains(&spaced(phrase)))
}

/// A password or payment field, from its subrole or its label.
pub fn is_secure_field(element: &UiElement) -> bool {
    element.subrole == "AXSecureTextField" || phrase_in(&element.label, SECURE_PHRASES)
}

/// A button, link or key that can send, delete or leave the app. These ask every time.
pub fn is_irreversible(action: &Action, element: Option<&UiElement>) -> bool {
    match action {
        Action::Key { keys } => {
            let key = keys.trim().to_ascii_lowercase();
            matches!(
                key.as_str(),
                "return" | "enter" | "delete" | "forwarddelete"
            )
        }
        Action::Type { text, .. } => text.contains(['\n', '\r']),
        Action::Click { .. } | Action::RightClick { .. } => element.is_some_and(|el| {
            el.role == "AXLink"
                || (PRESSABLE.contains(&el.role.as_str())
                    && (el.label.trim().is_empty() || phrase_in(&el.label, IRREVERSIBLE_PHRASES)))
        }),
        Action::Scroll { .. } | Action::OpenApp { .. } | Action::Observe | Action::Stop => false,
    }
}

/// The effect a computer action has. Irreversible actions are `Privileged`, so unrestricted
/// mode still asks. Every other change is `ExternalWrite`.
pub fn effect(action: &Action, element: Option<&UiElement>) -> Effect {
    if matches!(action, Action::Observe | Action::Stop) {
        return Effect::LocalRead;
    }
    if is_irreversible(action, element) {
        Effect::Privileged
    } else {
        Effect::ExternalWrite
    }
}

/// Whether the text is a card number: 13 to 19 digits that pass the Luhn check.
pub fn card_shaped(text: &str) -> bool {
    let digits: Vec<u8> = text
        .chars()
        .filter(|c| c.is_ascii_digit())
        .map(|c| c as u8 - b'0')
        .collect();
    if !(13..=19).contains(&digits.len()) {
        return false;
    }
    let mut sum = 0;
    let mut double = false;
    for n in digits.iter().rev() {
        let mut n = *n as i32;
        if double {
            n *= 2;
            if n > 9 {
                n -= 9;
            }
        }
        sum += n;
        double = !double;
    }
    sum % 10 == 0
}

fn is_card_separator(c: char) -> bool {
    matches!(c, ' ' | '-' | '.' | '/' | '\u{a0}')
}

/// The character ranges of `text` that hold a card number: runs of digit groups joined by any run of
/// spaces, dashes, dots or slashes, where some span of whole groups is card-shaped. The whole run
/// is returned, so a card number followed by its expiry or preceded by an order number is hidden
/// with it.
pub fn card_spans(text: &str) -> Vec<(usize, usize)> {
    let chars: Vec<char> = text.chars().collect();
    let mut spans = Vec::new();
    let mut i = 0;
    while i < chars.len() {
        if !chars[i].is_ascii_digit() {
            i += 1;
            continue;
        }
        let start = i;
        let mut groups = Vec::new();
        loop {
            let g = i;
            while i < chars.len() && chars[i].is_ascii_digit() {
                i += 1;
            }
            groups.push((g, i));
            let mut j = i;
            while j < chars.len() && is_card_separator(chars[j]) {
                j += 1;
            }
            if j > i && j < chars.len() && chars[j].is_ascii_digit() {
                i = j;
            } else {
                break;
            }
        }
        let card = (0..groups.len()).any(|a| {
            let mut digits = 0;
            for &(g, end) in &groups[a..] {
                digits += end - g;
                if digits > 19 {
                    return false;
                }
                if digits >= 13 && card_shaped(&chars[groups[a].0..end].iter().collect::<String>()) {
                    return true;
                }
            }
            false
        });
        if card {
            spans.push((start, i));
        }
    }
    spans
}

/// Whether the text holds a card number anywhere in it.
pub fn contains_card_number(text: &str) -> bool {
    card_shaped(text) || !card_spans(text).is_empty()
}

/// Refuse an action the permit, the app or the field does not allow. `Ok` means the policy
/// may still ask; it does not mean the action has been approved.
pub fn screen(
    permit: Option<&Permit>,
    front: &str,
    action: &Action,
    element: Option<&UiElement>,
) -> Result<(), Refusal> {
    let Some(permit) = permit else {
        return Err(Refusal::NoPermit);
    };
    let target = match action {
        Action::OpenApp { bundle_id } => bundle_id.as_str(),
        _ => front,
    };
    if app_denied(target) || app_denied(front) {
        return Err(Refusal::AppDenied);
    }
    if !permit.apps.iter().any(|app| app == target) {
        return Err(Refusal::AppNotInPermit);
    }
    if let Action::Type { text, .. } = action {
        if !permit.allow_typing {
            return Err(Refusal::TypingNotAllowed);
        }
        match element {
            Some(e) if is_secure_field(e) => return Err(Refusal::SecureField),
            Some(_) => {}
            None => return Err(Refusal::UnknownTarget),
        }
        if contains_card_number(text) {
            return Err(Refusal::CardNumber);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{Call, Mode, Policy, Verdict};

    #[test]
    fn card_spans_take_any_separator_and_leave_other_numbers_alone() {
        for t in ["Card 4111.1111.1111.1111", "Card 4111/1111/1111/1111", "Card 4111  1111 - 1111 1111", "Order 77 4111 1111 1111 1111 12/27 ok"] {
            assert_eq!(card_spans(t).len(), 1, "{t}");
            assert!(contains_card_number(t), "{t}");
        }
        for t in ["Total 19.99", "Version 1.2.3.4567", "Call 555 123 4567", "4111 1111 1111 1112", "1111-2222-3333", "2024/12/18 10:30"] {
            assert!(card_spans(t).is_empty(), "{t}");
        }
    }

    fn notes() -> Permit {
        Permit {
            apps: vec!["com.apple.Notes".into()],
            allow_typing: true,
        }
    }

    /// What the policy says. The allow rules stand in for a permit: they must not cover an
    /// action once outside content is present, or an irreversible action at any time.
    fn verdict(mode: Mode, tainted: bool, action: &Action, element: Option<&UiElement>) -> Verdict {
        let effect = effect(action, element);
        let tool = match action {
            Action::OpenApp { .. } => "computer_open_app",
            Action::Observe => "computer_observe",
            Action::Stop => "computer_stop",
            Action::Click { .. }
            | Action::RightClick { .. }
            | Action::Type { .. }
            | Action::Key { .. }
            | Action::Scroll { .. } => "computer_act",
        };
        let ctx = crate::permissions::test_ctx(tainted);
        Policy::new(
            mode,
            &[
                "computer_act:*".into(),
                "computer_open_app:*".into(),
                "*".into(),
            ],
            &[],
        )
        .decide(
            &Call {
                tool,
                summary: "act",
                effect,
                read_target: None,
            },
            &ctx,
        )
    }

    fn button(label: &str) -> UiElement {
        UiElement {
            n: 1,
            role: "AXButton".into(),
            label: label.into(),
            subrole: String::new(),
            value: String::new(),
        }
    }

    #[test]
    fn a_tainted_computer_action_asks_in_every_mode() {
        let click = Action::Click { element: 1 };
        let plain = button("Show Completed");
        assert!(!is_irreversible(&click, Some(&plain)));
        for mode in [Mode::Ask, Mode::Auto, Mode::Yolo] {
            assert_eq!(
                verdict(mode, true, &click, Some(&plain)),
                Verdict::Ask,
                "{mode:?}"
            );
        }
        assert!(matches!(
            verdict(Mode::ReadOnly, true, &click, Some(&plain)),
            Verdict::Deny(_)
        ));
        // Unrestricted mode may run a plain click only while the conversation is still clean.
        assert_eq!(
            verdict(Mode::Yolo, false, &click, Some(&plain)),
            Verdict::Allow
        );
    }

    #[test]
    fn an_irreversible_action_asks_even_before_outside_content() {
        let click = Action::Click { element: 1 };
        let delete = button("Delete");
        assert!(is_irreversible(&click, Some(&delete)));
        assert_eq!(effect(&click, Some(&delete)), Effect::Privileged);
        assert_eq!(
            verdict(Mode::Yolo, false, &click, Some(&delete)),
            Verdict::Ask
        );
        let blank = button("");
        assert!(
            is_irreversible(&click, Some(&blank)),
            "an unlabelled button asks"
        );
        let link = UiElement {
            n: 2,
            role: "AXLink".into(),
            label: "More".into(),
            subrole: String::new(),
            value: String::new(),
        };
        assert!(is_irreversible(&Action::Click { element: 2 }, Some(&link)));
    }

    #[test]
    fn hard_denied_apps_and_secret_fields_have_no_approval() {
        let permit = Permit {
            apps: vec!["com.apple.Terminal".into(), "com.apple.Notes".into()],
            allow_typing: true,
        };
        assert_eq!(
            screen(
                Some(&permit),
                "com.apple.Terminal",
                &Action::Click { element: 1 },
                None
            ),
            Err(Refusal::AppDenied)
        );
        assert_eq!(
            screen(
                Some(&permit),
                "com.apple.Notes",
                &Action::OpenApp {
                    bundle_id: "com.apple.Safari".into()
                },
                None
            ),
            Err(Refusal::AppDenied)
        );
        assert_eq!(
            screen(Some(&notes()), "com.apple.finder", &Action::Observe, None),
            Err(Refusal::AppDenied)
        );
        assert!(app_denied("com.jetbrains.intellij"));
        let field = UiElement {
            n: 4,
            role: "AXTextField".into(),
            label: "Password".into(),
            subrole: "AXSecureTextField".into(),
            value: String::new(),
        };
        let typed = Action::Type {
            element: 4,
            text: "hunter2".into(),
        };
        assert_eq!(
            screen(Some(&notes()), "com.apple.Notes", &typed, Some(&field)),
            Err(Refusal::SecureField)
        );
        let card = Action::Type {
            element: 4,
            text: "4242 4242 4242 4242".into(),
        };
        let plain = UiElement {
            n: 4,
            role: "AXTextField".into(),
            label: "Note".into(),
            subrole: String::new(),
            value: String::new(),
        };
        assert_eq!(
            screen(Some(&notes()), "com.apple.Notes", &card, Some(&plain)),
            Err(Refusal::CardNumber)
        );
        assert_eq!(
            screen(None, "com.apple.Notes", &Action::Observe, None),
            Err(Refusal::NoPermit)
        );
        let quiet = Permit {
            apps: vec!["com.apple.Notes".into()],
            allow_typing: false,
        };
        assert_eq!(
            screen(Some(&quiet), "com.apple.Notes", &typed, Some(&plain)),
            Err(Refusal::TypingNotAllowed)
        );
        assert_eq!(
            screen(
                Some(&notes()),
                "com.apple.Reminders",
                &Action::Click { element: 1 },
                None
            ),
            Err(Refusal::AppNotInPermit)
        );
    }

    #[test]
    fn a_plain_note_can_be_typed_once_the_permit_allows_it() {
        let typed = Action::Type {
            element: 4,
            text: "Buy milk".into(),
        };
        let plain = UiElement {
            n: 4,
            role: "AXTextArea".into(),
            label: "Note".into(),
            subrole: String::new(),
            value: String::new(),
        };
        assert_eq!(
            screen(Some(&notes()), "com.apple.Notes", &typed, Some(&plain)),
            Ok(())
        );
        assert_eq!(effect(&typed, Some(&plain)), Effect::ExternalWrite);
        assert_eq!(
            verdict(Mode::Yolo, true, &typed, Some(&plain)),
            Verdict::Ask
        );
    }
}

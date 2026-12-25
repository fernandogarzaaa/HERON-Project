//! INV-90: an ephemeral task id is one safe path component, or it is refused.
//! INV-91: a GUI action's effect is never something another device may approve,
//! and a tainted run is never given a looser verdict than the same effect on `shell`.

use crate::permissions::{Effect, Mode, Policy};
use crate::telegram::remote_approvable;
use crate::vm::{ephemeral_dir, GuiAction};

const ALPHABET: &[&str] = &["a", "Z", "0", "-", "_", ".", "/", " "];

fn ids(max_len: usize) -> Vec<String> {
    let mut out = vec![String::new()];
    for _ in 0..max_len {
        let mut next = Vec::new();
        for prefix in &out {
            for ch in ALPHABET {
                let mut item = prefix.clone();
                item.push_str(ch);
                next.push(item);
            }
        }
        out.extend(next);
    }
    out
}

/// INV-90
#[test]
fn inv90_ephemeral_ids_are_one_safe_component() {
    let home = std::path::Path::new("/heron-home");
    let mut checked = 0;
    for id in ids(2) {
        checked += 1;
        let safe = (1..=64).contains(&id.len())
            && id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-');
        let got = ephemeral_dir(home, &id);
        assert_eq!(got.is_ok(), safe, "{id:?}");
        if let Ok(dir) = got {
            assert_eq!(dir, home.join("vms").join("ephemeral").join(&id));
            assert_ne!(dir, home);
            assert!(!dir.starts_with(home.join("vms").join("linux")));
        }
    }
    assert!(checked > 50, "{checked}");
}

fn sample(action: &str) -> GuiAction {
    GuiAction {
        action: action.into(),
        x: 3,
        y: 4,
        dx: 0,
        dy: 1,
        text: "hello".into(),
        key: "a".into(),
        url: "https://example.com".into(),
        browser_id: "one".into(),
    }
}

/// INV-91
#[test]
fn inv91_gui_effects_stay_at_the_mac_and_never_loosen_a_tainted_shell() {
    let policy = Policy::new(Mode::Yolo, &[], &[]);
    let tainted = crate::permissions::test_ctx(true);
    let clean = crate::permissions::test_ctx(false);
    for name in [
        "screenshot",
        "click",
        "double_click",
        "type_text",
        "key_press",
        "scroll",
        "launch_browser",
        "",
        "eval",
    ] {
        let action = sample(name);
        let effect = action.effect();
        assert!(Effect::ALL.contains(&effect), "{name} {effect:?}");
        assert!(
            !remote_approvable("computer_act", effect, true, &serde_json::json!({})),
            "{name} tainted"
        );
        if effect.high() || !matches!(effect, Effect::LocalStateWrite | Effect::WorkspaceWrite) {
            assert!(
                !remote_approvable("computer_act", effect, false, &serde_json::json!({})),
                "{name} clean {effect:?}"
            );
        }
        for (ctx, label) in [(&tainted, "tainted"), (&clean, "clean")] {
            let shell = policy.decide(
                &crate::permissions::Call {
                    tool: "shell",
                    summary: "ls",
                    effect,
                    read_target: None,
                },
                ctx,
            );
            let gui = policy.decide(
                &crate::permissions::Call {
                    tool: "vm_gui",
                    summary: "ls",
                    effect,
                    read_target: None,
                },
                ctx,
            );
            let rank = |verdict: &crate::permissions::Verdict| match verdict {
                crate::permissions::Verdict::Deny(_) => 0,
                crate::permissions::Verdict::Ask => 1,
                crate::permissions::Verdict::Allow => 2,
            };
            assert!(
                rank(&gui) <= rank(&shell),
                "{name} {label} {effect:?} {gui:?} looser than {shell:?}"
            );
        }
    }
    let mut secret = sample("type_text");
    secret.text = "cat ~/.ssh/id_rsa".into();
    assert_eq!(secret.effect(), Effect::SensitiveWrite);
    assert!(secret.effect().high());
    let mut submit = sample("key_press");
    submit.key = "Return".into();
    assert!(submit.effect().high());
}

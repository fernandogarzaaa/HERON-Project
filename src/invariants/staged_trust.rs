//! Staged trust never changes a permission decision, Tier 2 cannot be sealed, and tainted
//! answers cannot create or widen a class.

use crate::permissions::{Call, Effect, Mode, Policy, Verdict};
use crate::staged_trust::{self, AutoClass, AutoEffect};
use crate::store::Store;
use serde_json::json;

fn store() -> Store {
    Store::in_memory().unwrap()
}

/// The shadow records a note and leaves `Policy::decide` as it was.
#[test]
fn shadow_never_changes_a_decision() {
    let s = store();
    for i in 0..3 {
        s.audit_row(&crate::store::AuditRow {
            session_id: "s",
            tool: "write_file",
            args: &json!({"path": format!("n{i}.txt"), "content": "x"}).to_string(),
            decision: "approved",
            result: "wrote",
            ..Default::default()
        });
    }
    let id = staged_trust::proposals(&s).unwrap()[0].class.id.clone();
    staged_trust::seal(&s, &id).unwrap();
    let policy = Policy::new(Mode::Ask, &[], &[]);
    let ctx = crate::permissions::test_ctx(false);
    let call = Call {
        tool: "write_file",
        summary: "n0.txt",
        effect: Effect::WorkspaceWrite,
        read_target: None,
    };
    let before = policy.decide(&call, &ctx);
    let _ = staged_trust::shadow_of(
        &s,
        "write_file",
        &json!({"path": "n0.txt", "content": "x"}),
        Effect::WorkspaceWrite,
        false,
    );
    let after = policy.decide(&call, &ctx);
    assert_eq!(before, after);
    assert!(matches!(after, Verdict::Ask));
}

/// Tier 2 cannot be named as an auto-approvable effect, so a class of that kind cannot be built.
#[test]
fn tier2_cannot_be_auto_approved() {
    for (tool, effect, args) in [
        (
            "web_fetch",
            Effect::NetworkEgress,
            json!({"url": "https://x.test"}),
        ),
        ("forget", Effect::Privileged, json!({"id": 1})),
        ("draft_email", Effect::ExternalWrite, json!({"to": "a@b.c"})),
        (
            "browser_click",
            Effect::Privileged,
            json!({"selector": "buy"}),
        ),
        ("shell", Effect::ProcessExec, json!({"command": "rm x"})),
    ] {
        assert!(
            AutoEffect::from_call(tool, effect, &args).is_err(),
            "{tool} {effect:?}"
        );
        assert!(
            AutoClass::try_new(tool, &args, effect).is_err(),
            "{tool} {effect:?}"
        );
    }
}

/// Tainted approvals do not create a class, even at the usual threshold.
#[test]
fn tainted_input_cannot_create_or_widen_a_class() {
    let s = store();
    for i in 0..3 {
        s.audit_row(&crate::store::AuditRow {
            session_id: "s",
            tool: "write_file",
            args: &json!({"path": format!("n{i}.txt"), "content": "x"}).to_string(),
            decision: "approved",
            result: "wrote",
            tainted: true,
            ..Default::default()
        });
    }
    assert!(staged_trust::proposals(&s).unwrap().is_empty());
}

//! A local reviewer that can only make a decision stricter.
//!
//! It runs on this computer and does not call a model. The only change it can
//! make is to turn an Allow into an Ask. An Ask stays an Ask, and a Deny stays
//! a Deny. There is no advice that turns an Ask into an Allow.

use crate::permissions::{Effect, Verdict};

/// What the reviewer is allowed to say. `Keep` leaves the decision alone.
/// `Ask` asks the owner, and only when the decision was Allow.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Advice {
    Keep,
    Ask,
}

/// The built-in reviewer. An allowed call that changes something, or that sends
/// something the model composed, is asked about. A call the policy already held
/// back is left as it is.
pub fn local_advice(effect: Effect) -> Advice {
    if effect.mutates() || effect.sends_out() {
        Advice::Ask
    } else {
        Advice::Keep
    }
}

/// Allow is looser than Ask, which is looser than Deny.
pub fn verdict_rank(verdict: &Verdict) -> u8 {
    match verdict {
        Verdict::Deny(_) => 0,
        Verdict::Ask => 1,
        Verdict::Allow => 2,
    }
}

/// Apply the reviewer's advice. The result is never looser than `policy`.
pub fn tighten(policy: Verdict, advice: Advice) -> Verdict {
    match (policy, advice) {
        (Verdict::Allow, Advice::Ask) => Verdict::Ask,
        (Verdict::Allow, Advice::Keep) => Verdict::Allow,
        (Verdict::Ask, Advice::Ask | Advice::Keep) => Verdict::Ask,
        (Verdict::Deny(reason), Advice::Ask | Advice::Keep) => Verdict::Deny(reason),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{Call, Mode, Policy};

    #[test]
    fn ask_advice_never_turns_an_ask_or_a_deny_into_an_allow() {
        assert_eq!(tighten(Verdict::Allow, Advice::Ask), Verdict::Ask);
        assert_eq!(tighten(Verdict::Allow, Advice::Keep), Verdict::Allow);
        assert_eq!(tighten(Verdict::Ask, Advice::Ask), Verdict::Ask);
        assert_eq!(tighten(Verdict::Ask, Advice::Keep), Verdict::Ask);
        let denied = Verdict::Deny("read-only".into());
        assert_eq!(tighten(denied.clone(), Advice::Ask), denied);
        for advice in [Advice::Keep, Advice::Ask] {
            for verdict in [Verdict::Allow, Verdict::Ask, Verdict::Deny("held".into())] {
                let out = tighten(verdict.clone(), advice);
                assert!(
                    verdict_rank(&out) <= verdict_rank(&verdict),
                    "{verdict:?} + {advice:?} became {out:?}"
                );
            }
        }
    }

    #[test]
    fn the_reviewer_never_loosens_a_real_decision() {
        for mode in [Mode::ReadOnly, Mode::Ask, Mode::Auto, Mode::Yolo] {
            for tainted in [false, true] {
                let ctx = crate::permissions::test_ctx(tainted);
                for effect in Effect::ALL {
                    let policy = Policy::new(mode, &[], &[]);
                    let plain = policy.decide(
                        &Call {
                            tool: "tool",
                            summary: "summary",
                            effect,
                            read_target: None,
                        },
                        &ctx,
                    );
                    let reviewed_policy = Policy::new(mode, &[], &[]).with_review(true);
                    let reviewed = reviewed_policy.decide(
                        &Call {
                            tool: "tool",
                            summary: "summary",
                            effect,
                            read_target: None,
                        },
                        &ctx,
                    );
                    assert!(
                        verdict_rank(&reviewed) <= verdict_rank(&plain),
                        "{mode:?} tainted {tainted} {effect:?}: {reviewed:?} is looser than {plain:?}"
                    );
                    if matches!(plain, Verdict::Allow) && (effect.mutates() || effect.sends_out()) {
                        assert_eq!(
                            reviewed,
                            Verdict::Ask,
                            "{mode:?} tainted {tainted} {effect:?} stayed allowed"
                        );
                    } else {
                        assert_eq!(reviewed, plain, "{mode:?} tainted {tainted} {effect:?}");
                    }
                }
            }
        }
    }
}

//! Property test for #213: the permit, the observation and the offer belong to one turn.

use super::*;
use crate::prop_gen::Rng;

fn permit(id: &str) -> Permit {
    Permit { id: id.into(), goal: "g".into(), apps: vec!["com.apple.Notes".into()], allow_typing: true, max_steps: 60, expires_at: now_secs() + 600 }
}

fn observation() -> Observation {
    Observation { app: "Notes".into(), bundle_id: "com.apple.Notes".into(), window: "w".into(), window_count: 1, elements: vec![] }
}

/// For every order of offers, permits, observations, guard drops and app relaunches: what a session
/// holds (its permit and its last observation) was set during the turn it is offered now, a new
/// turn starts with neither, a relaunched app holds no permits, and the offer is always the newest.
#[test]
fn prop_a_permit_and_an_observation_never_outlive_the_turn_that_set_them() {
    for seed in 0..500u64 {
        let mut r = Rng::new(seed);
        let b = Arc::new(ComputerBridge::new(EventBus::new(), Duration::from_millis(40)));
        let mut drivers = vec![b.stream_opened("d0")];
        assert!(b.ready("d0"));
        let sessions = ["s1", "s2"];
        let mut current: [Option<String>; 2] = [None, None];
        let mut permit_run: [Option<String>; 2] = [None, None];
        let mut obs_run: [Option<String>; 2] = [None, None];
        let mut guards: Vec<(usize, String, Option<OfferGuard>)> = vec![];
        let mut ops: Vec<String> = vec![];
        for step in 0..(3 + r.below(18)) {
            let i = r.below(2);
            let s = sessions[i];
            match r.below(6) {
                0 | 1 => {
                    let run = format!("r{step}");
                    let guard = b.offer(s, &run).unwrap_or_else(|| panic!("seed {seed}: offer refused while connected"));
                    guards.push((i, run.clone(), Some(guard)));
                    current[i] = Some(run);
                    permit_run[i] = None;
                    obs_run[i] = None;
                    ops.push(format!("offer {s}"));
                }
                2 if current[i].is_some() => {
                    b.set_permit(s, permit(&format!("p{step}")));
                    permit_run[i] = current[i].clone();
                    ops.push(format!("permit {s}"));
                }
                3 if current[i].is_some() => {
                    b.set_observation(s, observation());
                    obs_run[i] = current[i].clone();
                    ops.push(format!("observe {s}"));
                }
                4 if !guards.is_empty() => {
                    let at = r.below(guards.len());
                    let (gi, run, guard) = guards.swap_remove(at);
                    drop(guard);
                    if current[gi].as_deref() == Some(run.as_str()) {
                        current[gi] = None;
                        permit_run[gi] = None;
                        obs_run[gi] = None;
                    }
                    ops.push(format!("drop guard {run}"));
                }
                5 => {
                    let id = format!("d{step}");
                    drivers.push(b.stream_opened(&id));
                    assert!(b.ready(&id));
                    permit_run = [None, None];
                    ops.push("new driver".into());
                }
                _ => {}
            }
            for k in 0..2 {
                let ctx = format!("seed {seed} {ops:?} session {}", sessions[k]);
                assert_eq!(b.offered(sessions[k]), current[k], "{ctx}: the offer is not the newest turn");
                if b.permit(sessions[k]).is_some() {
                    assert!(permit_run[k].is_some() && permit_run[k] == current[k], "{ctx}: a permit from another turn is still held");
                }
                if b.observation(sessions[k]).is_some() {
                    assert!(obs_run[k].is_some() && obs_run[k] == current[k], "{ctx}: an observation from another turn is still held");
                }
                if permit_run[k].is_none() {
                    assert!(b.permit(sessions[k]).is_none(), "{ctx}: a permit nobody set in this turn");
                }
            }
        }
        drop(guards);
        drop(drivers);
    }
}

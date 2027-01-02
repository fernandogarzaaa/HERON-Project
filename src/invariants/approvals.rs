//! Property-based invariants for parked approval state transitions and crash recovery.

use super::Rng;
use crate::store::Store;

#[test]
fn inv_parked_approval_claim_is_single_winner_and_recovery_respects_skip() {
    let seed = 0x4150_5052_4F56_0001u64;
    let mut rng = Rng::new(seed);

    for trial in 0..40 {
        let dir = tempfile::tempdir().unwrap();
        let store = Store::open(&dir.path().join("heron.db")).unwrap();
        let sid = store.create_session(&format!("s-{trial}"), "mac").unwrap();

        let count = 2 + rng.below(6);
        let mut ids = Vec::new();
        for i in 0..count {
            let id = store
                .park_approval(
                    &sid,
                    "write_file",
                    &format!(r#"{{"path":"f{i}.txt"}}"#),
                    &format!("Write f{i}.txt"),
                    "",
                    "write",
                    rng.below(2) == 1,
                    "Mac",
                )
                .unwrap();
            ids.push(id);
        }

        // Every parked approval starts waiting
        assert!(
            store.waits_for_approval(&sid).unwrap(),
            "seed={seed} trial={trial}: session should wait for newly parked approvals"
        );

        // Claim a random subset: first claim MUST succeed, any second claim MUST fail
        let mut claimed = Vec::new();
        for &id in &ids {
            if rng.below(2) == 0 {
                assert!(
                    store.claim_approval(id).unwrap(),
                    "seed={seed} trial={trial}: first claim of approval {id} failed"
                );
                assert!(
                    !store.claim_approval(id).unwrap(),
                    "seed={seed} trial={trial}: duplicate claim of approval {id} succeeded!"
                );
                claimed.push(id);
            }
        }

        // Recover interrupted approvals while skipping half of the claimed ones
        let skip: Vec<i64> = claimed.iter().copied().filter(|_| rng.below(2) == 0).collect();
        let expected_recovered = claimed.len() - skip.len();
        let recovered = store.recover_interrupted_approvals(&skip).unwrap();
        assert_eq!(
            recovered, expected_recovered,
            "seed={seed} trial={trial}: recovered count mismatch (claimed={claimed:?}, skip={skip:?})"
        );

        // Every skipped approval MUST still be 'running'
        for &id in &skip {
            let row = store.get_approval(id).unwrap();
            assert_eq!(
                row.status, "running",
                "seed={seed} trial={trial}: skipped approval {id} did not remain running"
            );
        }
    }
}

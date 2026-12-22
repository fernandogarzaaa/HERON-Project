//! Property tests for audit A2 and B1 (#212): the database key.

use super::*;
use crate::prop_gen::Rng;

#[derive(Debug, Clone, Copy)]
enum Op {
    Call,
    Lock,
    Unlock,
}

/// B1: for every order of reads, failures and calls, a key is minted only after a clean miss, a
/// stored key is never replaced, every success returns the same key, and a failed read leaves
/// no `db.key` behind. A2: once a call has succeeded, nothing reads the vault again.
#[test]
fn prop_a_keychain_read_error_never_mints_or_replaces_the_database_key() {
    for seed in 0..600u64 {
        let mut r = Rng::new(seed);
        let dir = tempfile::tempdir().unwrap();
        let home = dir.path().join("home");
        std::fs::create_dir_all(&home).unwrap();
        let canonical = dunce::canonicalize(&home).unwrap();
        test_vault::enroll(&canonical);
        let stored_at_start = r.chance(2).then(|| format!("{:064x}", r.next() as u128 * r.next() as u128));
        if let Some(k) = &stored_at_start {
            test_vault::write(&canonical, "heron_db_key", k).unwrap();
        }
        let ops: Vec<Op> = (0..1 + r.below(7)).map(|_| *r.pick(&[Op::Call, Op::Call, Op::Lock, Op::Unlock])).collect();
        let mut locked = false;
        let mut first_ok: Option<String> = None;
        let mut reads_when_first_ok = None;
        for (i, op) in ops.iter().enumerate() {
            let ctx = format!("seed {seed} ops {ops:?} at {i}");
            match op {
                Op::Lock => {
                    locked = true;
                    test_vault::set_unreadable(&canonical, "heron_db_key", true);
                }
                Op::Unlock => {
                    locked = false;
                    test_vault::set_unreadable(&canonical, "heron_db_key", false);
                }
                Op::Call => {
                    let before = test_vault::entries(&canonical);
                    let got = Config::database_key(&home);
                    match (&first_ok, got) {
                        (Some(k), Ok(now)) => assert_eq!(&now, k, "{ctx}: a second key"),
                        (Some(_), Err(e)) => panic!("{ctx}: a cached key must not fail: {e}"),
                        (None, Ok(now)) => {
                            assert!(database_key_ok(&now), "{ctx}");
                            assert!(!locked, "{ctx}: a locked vault produced a key");
                            if let Some(k) = &stored_at_start {
                                assert_eq!(&now, k, "{ctx}: the stored key was replaced");
                            }
                            first_ok = Some(now);
                            reads_when_first_ok = Some(test_vault::read_count(&canonical, "heron_db_key"));
                        }
                        (None, Err(_)) => {
                            assert!(locked, "{ctx}: a failure with a readable vault");
                            assert_eq!(test_vault::entries(&canonical), before, "{ctx}: a failed read changed the vault");
                            assert!(!home.join("db.key").exists(), "{ctx}: a failed read wrote db.key");
                        }
                    }
                }
            }
        }
        let after = test_vault::entries(&canonical);
        if let Some(k) = &stored_at_start {
            assert_eq!(after, vec![("heron_db_key".to_string(), k.clone())], "seed {seed} {ops:?}: the stored key changed");
        }
        if let (Some(at), Some(_)) = (reads_when_first_ok, &first_ok) {
            assert_eq!(test_vault::read_count(&canonical, "heron_db_key"), at, "seed {seed} {ops:?}: the vault was read again after a key was held");
        }
    }
}

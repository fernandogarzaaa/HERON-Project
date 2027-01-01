use crate::config::{test_vault, Config};
use std::path::Path;

const NAME: &str = "heron_db_key";

#[derive(Clone, Copy, Debug, PartialEq)]
enum Vault {
    Missing,
    Valid,
    Malformed,
    Unreadable,
}

#[derive(Clone, Copy, Debug, PartialEq)]
enum File {
    Missing,
    Valid,
    Malformed,
}

const VAULT_KEY: &str = "aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11aa11";
const FILE_KEY: &str = "bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22bb22";

fn home_in(dir: &Path, vault: Vault, file: File) -> std::path::PathBuf {
    let home = dir.join("home");
    std::fs::create_dir_all(&home).unwrap();
    let canonical = dunce::canonicalize(&home).unwrap();
    test_vault::enroll(&canonical);
    match vault {
        Vault::Missing => {}
        Vault::Valid => test_vault::write(&canonical, NAME, VAULT_KEY).unwrap(),
        Vault::Malformed => test_vault::write(&canonical, NAME, &format!("{VAULT_KEY}\n")).unwrap(),
        Vault::Unreadable => {
            test_vault::write(&canonical, NAME, VAULT_KEY).unwrap();
            test_vault::set_unreadable(&canonical, NAME, true);
        }
    }
    match file {
        File::Missing => {}
        File::Valid => std::fs::write(home.join("db.key"), FILE_KEY).unwrap(),
        File::Malformed => std::fs::write(home.join("db.key"), "not a key").unwrap(),
    }
    canonical
}

fn stored(home: &Path) -> Option<String> {
    test_vault::entries(home).into_iter().find(|(n, _)| n == NAME).map(|(_, v)| v)
}

/// INV-58: the database key is never minted over a key that may exist. Exhaustive over the vault
/// entry (missing, valid, unreadable) x the `db.key` file (missing, valid, malformed), with the
/// vault usable (enrolled test vault): an unreadable vault is an error that writes nothing; a valid
/// stored key is returned unchanged; a non-empty malformed `db.key` is an error that writes nothing;
/// a mint happens only on a clean miss (no vault entry and no non-empty file), and the key is then
/// read once per home (later calls hit the cache).
#[test]
fn inv58_the_database_key_is_never_minted_over_a_possible_key() {
    for vault in [Vault::Missing, Vault::Valid, Vault::Unreadable] {
        for file in [File::Missing, File::Valid, File::Malformed] {
            let dir = tempfile::tempdir().unwrap();
            let home = home_in(dir.path(), vault, file);
            let label = format!("{vault:?} {file:?}");
            let got = Config::database_key(&home);
            let ok = got.is_ok();
            match vault {
                Vault::Unreadable => {
                    assert!(got.is_err(), "{label}");
                    assert_eq!(stored(&home).as_deref(), Some(VAULT_KEY), "{label}");
                    let on_disk = std::fs::read_to_string(home.join("db.key")).ok();
                    assert_eq!(on_disk.as_deref(), match file { File::Missing => None, File::Valid => Some(FILE_KEY), File::Malformed => Some("not a key") }, "{label}");
                }
                Vault::Valid => assert_eq!(got.unwrap(), VAULT_KEY, "{label}"),
                Vault::Missing if file == File::Valid => assert_eq!(got.unwrap(), FILE_KEY, "{label}"),
                Vault::Missing if file == File::Malformed => {
                    assert!(got.is_err(), "{label}: {got:?}");
                    assert!(stored(&home).is_none(), "{label}: minted over a malformed db.key");
                    assert_eq!(std::fs::read_to_string(home.join("db.key")).unwrap(), "not a key", "{label}");
                }
                Vault::Missing => {
                    let key = got.unwrap();
                    assert_eq!(stored(&home).as_deref(), Some(key.as_str()), "{label}: minted into the vault");
                    assert!(!home.join("db.key").exists(), "{label}");
                }
                Vault::Malformed => unreachable!(),
            }
            if ok {
                let reads = test_vault::read_count(&home, NAME);
                let first = Config::database_key(&home).unwrap();
                for _ in 0..3 {
                    assert_eq!(Config::database_key(&home).unwrap(), first, "{label}");
                }
                assert_eq!(test_vault::read_count(&home, NAME), reads, "{label}: read once per home");
            }
        }
    }
}

/// A value in the vault that is no key at all is refused, and stays as it is.
#[test]
fn inv59_a_vault_value_that_is_no_key_is_refused_and_kept() {
    let dir = tempfile::tempdir().unwrap();
    let home = home_in(dir.path(), Vault::Missing, File::Missing);
    test_vault::write(&dunce::canonicalize(&home).unwrap_or(home.clone()), NAME, "not a key").unwrap();
    assert!(Config::database_key(&home).is_err());
    assert_eq!(stored(&home).as_deref(), Some("not a key"));
}

/// INV-59 (counterexample): a value already in the vault is never overwritten by a new key. A
/// stored value that is present but not exactly 64 hex digits (here the same key with a trailing
/// newline; the `db.key` path trims, the vault path does not) is treated as absent, a new key is
/// minted and written over it, and a database encrypted under the old key cannot be opened.
#[test]
fn inv59_a_present_vault_value_is_never_overwritten() {
    let dir = tempfile::tempdir().unwrap();
    let home = home_in(dir.path(), Vault::Malformed, File::Missing);
    let before = stored(&home);
    let got = Config::database_key(&home);
    assert_eq!(stored(&home), before, "returned {got:?}; the vault entry was replaced");
}

/// INV-67 (counterexample): every turn that comes in from another device runs under the ceiling
/// the owner set for it in Settings. Settings accepts `phone-call` (permissions::CHANNELS); the
/// remote-device route once asked for `channel_policy("phone")`, which has no row, so a `phone-call`
/// ceiling of read-only never applied and those turns ran at ask. A channel name with no row now
/// fails closed to read-only.
#[tokio::test]
async fn inv67_the_phone_ceiling_applies_to_phone_turns() {
    let dir = tempfile::tempdir().unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.ensure_home().unwrap();
    let app = crate::app::App::assemble(cfg, dir.path().join("ws"), crate::store::Store::in_memory().unwrap(), std::sync::Arc::new(crate::llm::ScriptedLlm::new(vec![]))).await.unwrap();
    app.policy.set_mode(crate::permissions::Mode::Auto);
    assert!(crate::permissions::CHANNELS.contains(&"phone-call"));
    app.store.set_channel_ceiling("phone-call", "readonly").unwrap();
    assert_eq!(app.channel_policy(crate::permissions::PHONE_CALL).mode(), crate::permissions::Mode::ReadOnly);
}

/// INV-67b: a channel name Settings has no ceiling row for runs read-only, whatever is stored under it.
#[test]
fn inv67b_an_unknown_channel_fails_closed() {
    for stored in [None, Some("ask"), Some("auto"), Some("yolo"), Some("readonly")] {
        for name in ["phone", "Phone", "", "phone_call", "telegramm"] {
            assert_eq!(crate::app::channel_ceiling(name, stored), crate::permissions::Mode::ReadOnly, "{name:?} {stored:?}");
        }
    }
    for name in crate::permissions::CHANNELS {
        assert_eq!(crate::app::channel_ceiling(name, None), crate::permissions::Mode::Ask, "{name}");
        assert_ne!(crate::app::channel_ceiling(name, Some("yolo")), crate::permissions::Mode::Yolo, "{name}");
    }
}

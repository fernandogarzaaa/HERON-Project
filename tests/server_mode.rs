//! The encrypted vault of a Heron on a server, and that no agent can reach its key. One test in a
//! process of its own, because the key file is named by an environment variable.
#![cfg(target_os = "linux")]

use heron::config::Config;
use heron::permissions::{classify_path, Effect};
use heron::sandbox::{self, Kind, Profile};

#[test]
fn a_server_keeps_its_keys_encrypted_and_away_from_agents() {
    use std::os::unix::fs::PermissionsExt;
    // Not under /tmp: a command gets a /tmp of its own there, which would hide the key anyway.
    let dir = tempfile::tempdir_in(env!("CARGO_TARGET_TMPDIR")).unwrap();
    let (home, keys, work) = (dir.path().join("heron"), dir.path().join("keys"), dir.path().join("work"));
    for folder in [&home, &keys, &work] {
        std::fs::create_dir(folder).unwrap();
    }
    let key = keys.join("vault.key");
    std::fs::write(&key, "5a".repeat(32)).unwrap();
    std::fs::set_permissions(&key, std::fs::Permissions::from_mode(0o600)).unwrap();
    let cfg = Config { home: home.clone(), ..Default::default() };

    // Without a vault, a connected app's key is refused and nothing is written.
    assert!(cfg.store_vault_only_secret("connector_mail", "tok-1").is_err());

    std::env::set_var(heron::file_vault::KEY_FILE_ENV, &key);
    cfg.store_vault_only_secret("connector_mail", "tok-1").unwrap();
    cfg.store_api_key("sk-model").unwrap();
    assert_eq!(cfg.vault_only_secret_checked("connector_mail").unwrap().as_deref(), Some("tok-1"));
    assert_eq!(cfg.stored_api_key().as_deref(), Some("sk-model"));
    assert!(!home.join("secrets.json").exists(), "nothing falls back to the readable file");
    cfg.delete_vault_only_secret("connector_mail").unwrap();
    assert!(!cfg.vault_only_secret_present("connector_mail"));

    // The database key goes to the vault too, and an existing one is found again.
    let database = Config::database_key(&home).unwrap();
    assert_eq!(cfg.secret("heron_db_key"), Some(database));
    assert!(!home.join("db.key").exists());

    // The file tools refuse the key, for reading and for writing.
    for write in [false, true] {
        assert_eq!(classify_path(&key, &work, &cfg, write), Effect::Refused, "write {write}");
    }
    // A command cannot see it either.
    if sandbox::available() != Kind::Bubblewrap {
        eprintln!("bubblewrap does not work here; skipping the command");
        return;
    }
    let shell = Profile::Shell { grants: vec![], protect: Default::default(), egress: None, toolchain: Default::default() };
    let (program, args) = sandbox::wrap(&cfg, &work, &shell).unwrap();
    let out = std::process::Command::new(program).args(args).args(["/bin/sh", "-c", &format!("cat '{}' '{}' 2>/dev/null; echo works", key.display(), home.join("vault.json").display())]).output().unwrap();
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "works");
}

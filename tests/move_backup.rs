//! `heron backup --move` on one computer and `heron restore` on another, with the real program.

use std::path::Path;
use std::process::{Command, Output, Stdio};

fn heron(home: &Path, password: Option<&str>, args: &[&str]) -> Output {
    let mut cmd = Command::new(env!("CARGO_BIN_EXE_heron"));
    cmd.args(args).env("HERON_HOME", home).env_remove("HERON_BACKUP_PASSWORD").stdin(Stdio::null());
    if let Some(password) = password {
        cmd.env("HERON_BACKUP_PASSWORD", password);
    }
    cmd.output().unwrap()
}

fn said(out: &Output) -> String {
    format!("{}{}", String::from_utf8_lossy(&out.stdout), String::from_utf8_lossy(&out.stderr))
}

#[test]
fn a_file_made_with_move_is_restored_with_its_password() {
    let dir = tempfile::tempdir().unwrap();
    let (old, new, file) = (dir.path().join("old"), dir.path().join("new"), dir.path().join("mine.heronbackup"));
    let path = file.to_str().unwrap();
    let password = Some("river otter 42");
    let store = heron::store::Store::open(&old.join("heron.db")).unwrap();
    let id = store.create_session("Ferry to Naxos", "user").unwrap();
    store.append_message(&id, &heron::llm::Message::user("book it")).unwrap();
    drop(store);

    let out = heron(&old, None, &["backup", "--move", "--to", path]);
    assert!(!out.status.success() && said(&out).contains("HERON_BACKUP_PASSWORD") && !file.exists(), "{}", said(&out));
    let out = heron(&old, password, &["backup", "--move", "--to", path]);
    assert!(out.status.success() && said(&out).contains("1 conversation(s)") && said(&out).contains("Not in the file"), "{}", said(&out));
    assert!(!said(&out).contains("river otter"));

    let out = heron(&new, Some("another password"), &["restore", path]);
    assert!(!out.status.success() && said(&out).contains("not the password"), "{}", said(&out));
    assert!(!new.join("heron.db").exists());
    let out = heron(&new, password, &["restore", path]);
    assert!(out.status.success() && said(&out).contains("Restored"), "{}", said(&out));
    assert!(said(&heron(&new, None, &["sessions"])).contains("Ferry to Naxos"));

    // While another Heron runs, the restore waits, and the next start puts it in place.
    let third = dir.path().join("third");
    std::fs::create_dir_all(&third).unwrap();
    let lock = std::fs::File::create(third.join("background.lock")).unwrap();
    lock.lock().unwrap();
    let out = heron(&third, password, &["restore", path]);
    assert!(out.status.success() && said(&out).contains("still running"), "{}", said(&out));
    assert!(!third.join("heron.db").exists());
    drop(lock);
    let out = heron(&third, None, &["sessions"]);
    assert!(String::from_utf8_lossy(&out.stdout).contains("Ferry to Naxos") && String::from_utf8_lossy(&out.stderr).contains("the backup is restored"), "{}", said(&out));

    // A plain copy still goes the way it always did.
    let copy = dir.path().join("copy.db");
    assert!(heron(&old, None, &["backup", "--to", copy.to_str().unwrap()]).status.success());
    let out = heron(&dir.path().join("fourth"), None, &["restore", copy.to_str().unwrap()]);
    assert!(out.status.success() && said(&out).contains("Restored Heron's data from"), "{}", said(&out));
}

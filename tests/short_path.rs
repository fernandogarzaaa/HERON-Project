//! Heron opened from Finder gets a PATH of system folders only. An AI tool installed with npm needs
//! `node` from a folder that is not on it.
#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;

#[test]
fn a_script_tool_runs_when_heron_starts_with_a_short_path() {
    let dir = tempfile::tempdir().unwrap();
    let bin = dir.path().join(".npm-global/bin");
    std::fs::create_dir_all(&bin).unwrap();
    // A stand-in `codex`, run by a stand-in `node` that only PATH can find.
    for (name, text) in [("codex", "#!/usr/bin/env heron-test-node\n"), ("heron-test-node", "#!/bin/sh\necho codex-cli 0.179.0\n")] {
        std::fs::write(bin.join(name), text).unwrap();
        std::fs::set_permissions(bin.join(name), std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    let out = std::process::Command::new(env!("CARGO_BIN_EXE_heron"))
        .arg("providers")
        .env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("HOME", dir.path())
        .env("HERON_HOME", dir.path().join("heron"))
        .env("HERON_TEST_ISOLATION", "1")
        .output()
        .unwrap();
    let said = String::from_utf8_lossy(&out.stdout);
    let codex = said.lines().find(|l| l.contains("codex-cli ")).unwrap_or_else(|| panic!("no codex line: {said}"));
    assert!(codex.contains("0.179.0"), "{codex}");
}

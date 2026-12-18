//! Random paths never loosen the share rule: a secret name is refused, and a plain
//! directory inside the workspace is shared only when it does not cover Heron's home.

use super::*;
use crate::prop_gen::Rng;
use std::fs;
use std::path::PathBuf;

#[test]
fn prop_secret_names_never_become_shared_folders() {
    let names = [
        ".ssh",
        ".env",
        ".env.local",
        "id_rsa",
        "notes",
        "src",
        "Keychains",
        "credentials.json",
        "token.pem",
        "readme",
    ];
    for seed in 0..80u64 {
        let mut rng = Rng::new(seed);
        let dir = tempfile::tempdir().unwrap();
        let workspace = dir.path().join("ws");
        let heron = dir.path().join("home");
        fs::create_dir_all(&workspace).unwrap();
        fs::create_dir_all(&heron).unwrap();
        let mut path = workspace.clone();
        let mut secret = false;
        for _ in 0..1 + rng.below(3) {
            let name = *rng.pick(&names);
            path.push(name);
            secret |= secret_component(name);
        }
        if path.is_file() {
            continue;
        }
        fs::create_dir_all(&path).unwrap();
        let ctx = ShareContext {
            workspace: &workspace,
            heron_home: &heron,
            user_home: None,
        };
        let result = check_share(&path, &ctx);
        if secret {
            assert!(result.is_err(), "seed {seed} shared {}", path.display());
        } else if path.starts_with(&workspace) {
            assert!(
                result.is_ok(),
                "seed {seed} refused {}: {result:?}",
                path.display()
            );
        }
        let outside = PathBuf::from(dir.path()).join("other");
        fs::create_dir_all(&outside).unwrap();
        assert!(check_share(&outside, &ctx).is_err(), "seed {seed}");
    }
}

// Which files of the repository Heron carries a copy of, so that it can read its own code. The build
// script and the program both read this file, so it uses nothing but the standard library.

/// Longest file carried. Longer ones are packed data, not something to read.
pub const MAX_FILE: u64 = 900_000;

/// Whether `path`, as git names it, is part of what Heron can read about itself: its code, how it is
/// built and published, and its guides. Recorded pictures, models, test data and old reviews are not.
pub fn carried(path: &str) -> bool {
    const FILES: [&str; 9] = ["AGENTS.md", "CHANGELOG.md", "Cargo.toml", "LICENSE", "README.md", "THIRD_PARTY_NOTICES.md", "assets/index.html", "build.rs", "rust-toolchain.toml"];
    const FOLDERS: [&str; 10] = [".github/workflows/", "docs/", "eval/", "ios/", "macos/", "packaging/", "scripts/", "shared/", "src/", "tests/"];
    const KINDS: [&str; 10] = [".entitlements", ".md", ".plist", ".py", ".rs", ".sh", ".swift", ".toml", ".xcconfig", ".yml"];
    const LEFT_OUT: [&str; 7] = ["docs/audits/", "docs/demo/", "docs/evals/", "docs/reviews/", "docs/designs/research/", "docs/designs/reviews/", "docs/spikes/"];
    FILES.contains(&path) || (FOLDERS.iter().any(|f| path.starts_with(f)) && KINDS.iter().any(|k| path.ends_with(k)) && !LEFT_OUT.iter().any(|f| path.starts_with(f)))
}

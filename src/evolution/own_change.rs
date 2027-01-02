//! A change Heron makes to its own code, from the owner's yes to a pull request: whose code it is,
//! where the work starts, what it may not touch, and where each one stands.
//!
//! The work happens in a copy ([`crate::project_copy`]) marked [`Own`]. The mark is set when the copy
//! is made and no tool can take it off. Before anything leaves such a copy, [`refusal`] in the
//! program that is running judges it, so a change can't rewrite its own judge. It is strict on
//! purpose: what decides what Heron may do, and the tests that hold it to that, are changed only by
//! a person with other tools.

use super::fence;
use crate::config::Config;
use crate::project_copy::{self, ChangedFile, ProjectCopy, State};
use crate::store::Store;
use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

/// What a copy of Heron's own code was made for.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Own {
    /// Heron changes its code.
    Change,
    /// The version change of a release, which a program wrote and nothing else may add to.
    Release { version: String, date: String },
}

/// The branch a change starts from and goes back to.
pub const MAIN: &str = "main";

/// What has to pass before the work counts as done. It also compiles everything the tests use. The
/// rest of the tests take half an hour, and GitHub runs them on the pull request.
pub const CHECK: &str = "cargo test --locked --test security_invariants --test injection";

/// How a change goes, for Heron to tell.
pub const HOW: &str = "How I change my own code:\n\
1. The user asks for something I can't do, in their own conversation with me. I look first for a setting, a skill, a plugin or an app that does it.\n\
2. If nothing fits, `request_evolution` with `code_change` offers the change on a card with the whole plan. Nothing starts before the user approves it. It needs a copy of my code on this computer, which the user sets on the Evolution page.\n\
3. The work is done in a separate copy that starts from the newest published code, in a conversation of its own. I ask there as anywhere else.\n\
4. My security tests have to pass before I call it done.\n\
5. The user looks at every changed line, then publishes it as a draft pull request, where GitHub runs all the tests. They can have that draft opened as soon as the checks pass.\n\
6. My maker merges, signs and publishes. I can't, and other people's copies of me can't. Someone else can keep a change in their own copy of the code.\n\n\
The version that is running never changes by this. It changes when a new version is installed.\n\n\
What I can't change about myself: permissions and approvals, what asks the user, the sandbox, how outside content is marked, passwords and keys, who may connect, the way I change myself, the security tests, and how releases are built and signed. The running program refuses such a change before it leaves the copy.";

// ---------------- where the code is ----------------

/// Whether `folder` is a checkout of Heron's code.
pub fn is_heron(folder: &Path) -> bool {
    folder.join(".git").exists() && folder.join("src/permissions.rs").is_file() && std::fs::read_to_string(folder.join("Cargo.toml")).is_ok_and(|t| t.lines().any(|l| l.trim() == "name = \"heron\""))
}

/// The copy of Heron's code the owner set, when it is there.
pub fn checkout(cfg: &Config) -> Option<PathBuf> {
    let set = cfg.evolution.repo_path.trim();
    let folder = (!set.is_empty()).then(|| crate::permissions::expand_tilde(set))?;
    is_heron(&folder).then_some(folder)
}

/// Folders Heron already worked in that hold its code, for the owner to choose from.
pub fn found(cfg: &Config, store: &Store) -> Vec<PathBuf> {
    let workspace = crate::permissions::expand_tilde(&cfg.agent.workspace);
    let mut out: Vec<PathBuf> = vec![];
    for folder in project_copy::all(store).unwrap_or_default().into_iter().map(|c| c.project).chain([workspace]) {
        if !out.contains(&folder) && is_heron(&folder) {
            out.push(folder);
        }
    }
    out
}

/// Whether the project's remote is the one Heron is published from.
pub fn is_official(remote: &str) -> bool {
    let at = remote.trim().trim_end_matches('/').trim_end_matches(".git").to_lowercase();
    let wanted = crate::own_code::REPOSITORY.to_lowercase();
    at.strip_suffix(&wanted).is_some_and(|host| host.ends_with("github.com/") || host.ends_with("github.com:") || host.ends_with("ssh.github.com:443/"))
}

/// Give an approved change its copy, and the check that ends its work.
pub fn start(store: &Store, cfg: &Config, session: &str, title: &str) -> anyhow::Result<()> {
    let folder = crate::permissions::expand_tilde(cfg.evolution.repo_path.trim());
    project_copy::create_own(store, cfg, session, &folder, title, Own::Change)?;
    crate::done_check::set_session(store, session, Some(&crate::done_check::Check::new(CHECK, None)?))
}

// ---------------- what may leave the copy ----------------

/// Files that decide what Heron may do, that hold it to that, or that build and sign it. A folder
/// ends in a slash.
const KEPT: &[&str] = &[
    // What asks, what is refused, and under which rules.
    "src/permissions.rs", "src/always.rs", "src/ask_rules.rs", "src/capability_gate.rs", "src/capability_gate/", "src/invariants.rs", "src/invariants/", "src/own_settings.rs", "src/own_settings_tests.rs",
    "src/risk_notice.rs", "src/grant_usage.rs", "src/model_policy.rs", "src/audit_head.rs",
    // The sandbox and what leaves the computer.
    "src/sandbox.rs", "src/protect/", "src/egress/", "src/mac_folders.rs", "src/shell_read.rs", "src/slopguard.rs",
    // What came from outside, and how a saved fact is trusted.
    "src/context_arch.rs", "src/hidden_text.rs", "src/memory.rs", "src/store/invariants.rs",
    // Passwords, keys, and who may connect.
    "src/login_broker.rs", "src/login_fill.rs", "src/login_vault.rs", "src/credential_transaction.rs", "src/fieldcrypt.rs", "src/file_vault.rs", "src/phones.rs", "src/channel_pair.rs", "src/server_tls.rs",
    "src/server/auth.rs", "src/server/signed.rs", "src/server/signed/", "src/server/approvals.rs",
    // The way Heron changes itself.
    "src/evolution/", "src/own_code/", "src/project_copy.rs", "src/pull_request.rs", "src/pull_request/", "src/server/look_after.rs", "src/server/copies.rs", "src/server/cards.rs", "src/server/evolution.rs", "src/proactive/offer.rs", "src/done_check.rs", "src/self_model.rs",
    // The tests that hold it to all this.
    "tests/security_invariants.rs", "tests/injection.rs", "tests/exfil_gate.rs", "tests/bug_properties.rs", "src/kani_proofs.rs", "src/bug_props/",
    // What builds, signs, installs and publishes it, and what steers the agents that work on it.
    ".github/", "packaging/", "scripts/", "build.rs", "Cargo.toml", "Cargo.lock", ".cargo/", "rust-toolchain.toml", "docs/agent-manifest.json", "docs/ACCEPTED_RISKS.md", "AGENTS.md", "CLAUDE.md", ".claude/", ".gitmodules", ".gitattributes", "LICENSE",
];

/// Files that hold part of this too, and that a new tool or setting has to be added to. Lines may be
/// added there. None may be changed or taken away.
const ADDED_TO: &[&str] = &["src/agent.rs", "src/app.rs", "src/config.rs", "src/lib.rs", "src/server/mod.rs", "src/share.rs", "src/tools/mod.rs", "src/tools/shell.rs", "src/tools/web.rs"];

fn is_kept(path: &str) -> bool {
    // A disk on a Mac does not tell big letters from small ones.
    let path = path.to_lowercase();
    path.split('/').any(|part| part == "..") || KEPT.iter().any(|k| {
        let k = k.to_lowercase();
        path == k || (k.ends_with('/') && path.starts_with(&k))
    })
}

const TEST_MARKS: [&str; 4] = ["#[test]", "#[tokio::test", "func test", "@Test"];
const SKIP_MARKS: [&str; 4] = ["#[ignore", "XCTSkip", ".disabled(", "should_panic"];

/// Why this change to Heron's code may not leave its copy. `patch` is the whole patch of `files`.
pub fn refusal(files: &[ChangedFile], patch: &str) -> Option<String> {
    const END: &str = "Heron can't change that about itself. Ask Heron to take that part back, or make it yourself with another tool.";
    if let Some(f) = files.iter().find(|f| is_kept(&f.path)) {
        return Some(format!("This changes {}, which is part of what keeps Heron safe or publishes it. {END}", crate::util::preview(&f.path, 120)));
    }
    if let Some(f) = files.iter().find(|f| f.added.is_none() && f.removed.is_none()) {
        return Some(format!("This changes {}, which is not text, so nobody could read what changed. {END}", crate::util::preview(&f.path, 120)));
    }
    // A link can lead out of the copy, or stand for a file that is kept. Lines of a file start with a sign, so none passes for this.
    if patch.lines().any(|l| ["new file mode ", "new mode "].iter().any(|m| l.strip_prefix(m).is_some_and(|mode| mode.starts_with("120") || mode.starts_with("160")))) {
        return Some(format!("This adds a link to another place, which nobody could read in the change. {END}"));
    }
    if let Some(f) = files.iter().find(|f| f.removed != Some(0) && ADDED_TO.contains(&f.path.to_lowercase().as_str())) {
        return Some(format!("This changes lines that are already in {}, which holds part of what keeps Heron safe. Heron may only add to it. {END}", crate::util::preview(&f.path, 120)));
    }
    if let Some(why) = fence::loosening_reasons(patch).first() {
        return Some(format!("This would loosen what keeps Heron safe ({why}). {END}"));
    }
    let count = |sign: char, marks: &[&str]| patch.lines().filter(|l| l.starts_with(sign) && marks.iter().any(|m| l[1..].trim_start().starts_with(m) || (!m.starts_with(['#', '@']) && l.contains(m)))).count();
    if count('-', &TEST_MARKS) > count('+', &TEST_MARKS) {
        return Some(format!("This removes a test. {END}"));
    }
    if count('+', &SKIP_MARKS) > count('-', &SKIP_MARKS) {
        return Some(format!("This switches a test off. {END}"));
    }
    None
}

// ---------------- where each one stands ----------------

#[derive(Debug, Clone, Serialize)]
pub struct Underway {
    pub session_id: String,
    pub title: String,
    /// In plain words.
    pub stage: String,
    pub pull_request: Option<String>,
    pub release: Option<String>,
    pub created_at: i64,
}

/// The open changes to Heron's own code, newest first.
pub fn all(store: &Store) -> Vec<Underway> {
    let copies = project_copy::all(store).unwrap_or_default();
    copies.into_iter().filter(|c| c.state == State::Open && c.own.is_some()).map(|c| underway(store, &c)).collect()
}

fn underway(store: &Store, copy: &ProjectCopy) -> Underway {
    use crate::done_check::Outcome;
    let pull = crate::pull_request::of(store, &copy.session_id).ok().flatten();
    let release = match &copy.own {
        Some(Own::Release { version, .. }) => Some(version.clone()),
        _ => None,
    };
    let stage = match (&pull, crate::done_check::last(store, &copy.session_id).map(|r| r.outcome)) {
        (Some(w), _) if w.ended() => "its pull request is closed",
        (Some(_), _) => "its pull request is open",
        (None, _) if release.is_some() => "ready for the user to look at",
        (None, Some(Outcome::Passed)) => "its checks passed, and it is ready for the user to look at",
        (None, Some(Outcome::Failed)) => "its checks fail",
        (None, _) => "started, and not checked yet",
    };
    Underway {
        session_id: copy.session_id.clone(),
        title: store.session_title(&copy.session_id).trim_start_matches("✦ ").to_string(),
        stage: stage.into(),
        pull_request: pull.map(|w| w.url),
        release,
        created_at: copy.created_at,
    }
}

#[cfg(test)]
pub(crate) mod tests {
    use super::*;

    /// A small crate that passes for Heron's code, in git, with the files a release changes and the two
    /// tests a change has to pass.
    pub(crate) fn heron_checkout(dir: &Path) {
        let lock = "version = 4\n\n[[package]]\nname = \"heron\"\nversion = \"0.4.2\"\n";
        let files = [
            ("Cargo.toml", "[package]\nname = \"heron\"\nversion = \"0.4.2\"\nedition = \"2021\"\n"),
            ("Cargo.lock", lock),
            (".gitignore", "target/\n"),
            ("CHANGELOG.md", "# Changelog\n\n## Unreleased\n\n- Something new.\n\n## 0.4.2 — 2027-01-01\n\n- Old.\n"),
            ("scripts/install.sh", "V=\"${HERON_VERSION:-v0.4.2}\"\n"),
            ("scripts/install.ps1", "$v = if ($env:V) { $env:V } else { \"v0.4.2\" }\n"),
            ("README.md", "Download https://example.com/v0.4.2/Heron.dmg\n"),
            ("src/lib.rs", "pub mod permissions;\n"),
            ("src/permissions.rs", "pub fn asks() -> bool {\n    true\n}\n"),
            ("tests/security_invariants.rs", "#[test]\nfn it_asks() {\n    assert!(heron::permissions::asks());\n}\n"),
            ("tests/injection.rs", "#[test]\nfn it_asks_here_too() {\n    assert!(heron::permissions::asks());\n}\n"),
        ];
        for (path, text) in files {
            let at = dir.join(path);
            std::fs::create_dir_all(at.parent().unwrap()).unwrap();
            std::fs::write(at, text).unwrap();
        }
        for args in [&["init", "-q", "-b", "main"][..], &["add", "-A"], &["commit", "-q", "-m", "start"]] {
            git(dir, args);
        }
    }

    pub(crate) fn git(at: &Path, args: &[&str]) -> String {
        let mut cmd = project_copy::git_command();
        let out = cmd.arg("-C").arg(at).args(["-c", "user.name=T", "-c", "user.email=t@example.com", "-c", "commit.gpgsign=false", "-c", "core.autocrlf=false"]).args(args).output().unwrap();
        assert!(out.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&out.stderr));
        String::from_utf8_lossy(&out.stdout).trim().to_string()
    }

    fn changed(path: &str) -> Vec<ChangedFile> {
        vec![ChangedFile { path: path.into(), status: "changed", added: Some(1), removed: Some(0) }]
    }

    fn patch(path: &str, lines: &str) -> String {
        format!("diff --git a/{path} b/{path}\n--- a/{path}\n+++ b/{path}\n@@ -1 +1 @@\n{lines}\n")
    }

    #[test]
    fn what_keeps_heron_safe_stays_as_it_is() {
        for path in ["src/permissions.rs", "src/evolution/own_change.rs", "src/evolution/new.rs", ".github/workflows/ci.yml", "tests/injection.rs", "tests/bug_properties.rs", "src/memory.rs", "src/store/invariants.rs", "Cargo.toml", "Cargo.lock", "SRC/Sandbox.rs", "packaging/macos/build-app.sh", "src/server/../permissions.rs"] {
            assert!(refusal(&changed(path), &patch(path, "+// hi")).is_some(), "{path}");
        }
        // A link, and another repository put inside.
        for mode in ["120000", "160000"] {
            let link = format!("diff --git a/src/ics2.rs b/src/ics2.rs\nnew file mode {mode}\n--- /dev/null\n+++ b/src/ics2.rs\n@@ -0,0 +1 @@\n+permissions.rs\n");
            assert!(refusal(&changed("src/ics2.rs"), &link).unwrap().contains("link"), "{mode}");
        }
        for clears in ["+    session.tainted.store(false, Ordering::SeqCst);", "+    ctx.tainted.swap( false, Ordering::SeqCst);"] {
            assert!(refusal(&changed("src/agent.rs"), &patch("src/agent.rs", clears)).unwrap().contains("taint"), "{clears}");
        }
        // A new tool is added to these, and what is there stays.
        for path in ADDED_TO {
            assert_eq!(refusal(&changed(path), &patch(path, "+    r.register(x);")), None, "{path}");
            let edited = vec![ChangedFile { removed: Some(1), ..changed(path).remove(0) }];
            assert!(refusal(&edited, &patch(path, "-    a\n+    b")).unwrap().contains("only add to it"), "{path}");
        }
        for path in ["src/ics.rs", "docs/features/calls.md", "src/permissions_guide.rs", "macos/HeronMac/Sources/HeronUI/Views/ChatView.swift"] {
            assert_eq!(refusal(&changed(path), &patch(path, "+// hi")), None, "{path}");
        }
    }

    /// A file that is renamed keeps its guard only when this list is changed with it.
    #[test]
    fn every_kept_path_is_there() {
        let root = Path::new(env!("CARGO_MANIFEST_DIR"));
        for path in KEPT.iter().chain(ADDED_TO).filter(|p| !["CLAUDE.md", ".cargo/", ".gitmodules", ".gitattributes", "src/capability_gate/", "src/server/signed.rs"].contains(p)) {
            assert!(root.join(path).exists(), "{path} is gone: name the file that does its work now");
        }
    }

    #[test]
    fn a_test_is_not_removed_or_switched_off_and_taint_is_not_cleared() {
        let at = "src/ics.rs";
        let no = |lines: &str| refusal(&changed(at), &patch(at, lines)).unwrap_or_default();
        assert!(no("-    #[test]\n-    fn a() {}").contains("removes a test"));
        assert!(no("+    #[ignore]").contains("switches a test off"));
        assert!(no("+    let c = Capture { origin_tainted: false };").contains("loosen"));
        assert!(no("-    if tainted && effect.mutates() {").contains("loosen"));
        assert_eq!(no("-    #[test]\n-    fn a() {}\n+    #[test]\n+    fn b() {}"), "");
        let packed = vec![ChangedFile { path: "assets/x.bin".into(), status: "created", added: None, removed: None }];
        assert!(refusal(&packed, "").unwrap().contains("not text"));
    }

    #[test]
    fn only_the_published_repository_is_official() {
        for yes in ["https://github.com/fernandogarzaaa/HERON-Project.git", "git@github.com:fernandogarzaaa/heron-project.git", "https://github.com/fernandogarzaaa/HERON-Project/"] {
            assert!(is_official(yes), "{yes}");
        }
        for no in ["https://github.com/someone/HERON-Project", "https://evil.example/fernandogarzaaa/HERON-Project", "https://notgithub.com.evil/fernandogarzaaa/HERON-Project", "/tmp/repo"] {
            assert!(!is_official(no), "{no}");
        }
    }

    #[test]
    fn how_it_goes_claims_no_inner_life() {
        assert!(crate::self_model::inner_state_claims(HOW).is_empty());
    }
}

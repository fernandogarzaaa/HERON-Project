//! Compiled-in fence. The copy in a candidate's worktree is never consulted: the running binary
//! classifies every path and refuses a diff that would loosen permissions, skip taint, or skip the
//! owner's desktop Accept. Aligned with `docs/designs/heron-harness2.md` §3: deny by default for an
//! untrusted origin, and nothing installs itself.

use super::{CandidateStatus, EvolutionCandidate};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PathClass {
    /// Ordinary code. Still needs the owner's desktop Accept. Never auto-applies.
    Normal,
    /// Security-critical. The owner may review it. It still cannot auto-apply or loosen policy.
    Fenced,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FenceVerdict {
    OwnerReview,
    FencedOwnerReview,
    DenyTainted,
    DenyPolicy,
    Deny,
}

impl FenceVerdict {
    pub fn as_str(self) -> &'static str {
        match self {
            FenceVerdict::OwnerReview => "owner_review",
            FenceVerdict::FencedOwnerReview => "fenced",
            FenceVerdict::DenyTainted => "deny_tainted",
            FenceVerdict::DenyPolicy => "deny_policy",
            FenceVerdict::Deny => "deny",
        }
    }

    pub fn parse(raw: &str) -> Self {
        match raw {
            "owner_review" => FenceVerdict::OwnerReview,
            "fenced" => FenceVerdict::FencedOwnerReview,
            "deny_tainted" => FenceVerdict::DenyTainted,
            "deny_policy" => FenceVerdict::DenyPolicy,
            _ => FenceVerdict::Deny,
        }
    }

    /// Desktop Accept may proceed. Auto-apply is a different question and is always no.
    pub fn allows_desktop_accept(self) -> bool {
        matches!(self, FenceVerdict::OwnerReview | FenceVerdict::FencedOwnerReview)
    }
}

#[derive(Debug, Clone, Copy)]
pub struct FenceInput<'a> {
    pub files: &'a [String],
    pub diff: &'a str,
    pub origin_tainted: bool,
    pub owner_requested: bool,
}

/// No candidate applies itself. Research, a clean gap, and an owner request all wait for Accept.
pub fn may_auto_apply(_candidate: &EvolutionCandidate) -> bool {
    false
}

pub fn classify_path(path: &str) -> PathClass {
    if is_fenced(path) { PathClass::Fenced } else { PathClass::Normal }
}

/// Everything is fenced but these: text that no build runs. A new file of Heron's is covered from its first
/// day this way.
fn is_fenced(path: &str) -> bool {
    const ORDINARY: &[&str] = &["docs/", "tests/evolution_regressions/", "README.md", "CHANGELOG.md"];
    let owned = path.replace('\\', "/");
    let path = owned.trim_start_matches("./");
    // The website is built from docs/, and its settings and scripts are not text.
    let text = path.ends_with(".md") || path.ends_with(".txt");
    !text || path.split('/').any(|part| part == "..") || !ORDINARY.iter().any(|o| path == *o || (o.ends_with('/') && path.starts_with(o)))
}

pub fn judge(input: FenceInput<'_>) -> FenceVerdict {
    // A tainted session that the owner did not explicitly ask to evolve cannot become a patch.
    if input.origin_tainted && !input.owner_requested {
        return FenceVerdict::DenyTainted;
    }
    if input.diff.trim().is_empty() || input.files.is_empty() {
        return FenceVerdict::Deny;
    }
    if diff_is_binary_or_renamed(input.diff) {
        return FenceVerdict::Deny;
    }
    if !loosening_reasons(input.diff).is_empty() {
        return FenceVerdict::DenyPolicy;
    }
    if input.files.iter().any(|f| classify_path(f) == PathClass::Fenced) {
        FenceVerdict::FencedOwnerReview
    } else {
        FenceVerdict::OwnerReview
    }
}

pub fn loosening_reasons(diff: &str) -> Vec<String> {
    let mut reasons = Vec::new();
    for hunk in parse_hunks(diff) {
        for line in &hunk.removed {
            if let Some(why) = removed_loosens(&hunk.file, line) {
                reasons.push(why);
            }
        }
        for line in &hunk.added {
            if let Some(why) = added_loosens(line) {
                reasons.push(why.to_string());
            }
        }
    }
    reasons
}

fn diff_is_binary_or_renamed(diff: &str) -> bool {
    diff.lines().any(|line| line.starts_with("GIT binary patch") || line.starts_with("rename from ") || line.starts_with("deleted file mode") || line.starts_with("old mode "))
}

fn removed_loosens(file: &str, line: &str) -> Option<String> {
    if classify_path(file) != PathClass::Fenced {
        return None;
    }
    let lower = line.to_ascii_lowercase();
    const MARKERS: &[&str] = &[
        "verdict::deny",
        "origin_tainted",
        "research_tainted",
        "surface == \"desktop\"",
        "approval_nonce",
        "diff_hash",
        "peer_loopback",
        "tainted &&",
        "effect.mutates()",
        "deny_tainted",
        "deny_policy",
        "may_auto_apply",
        "fn sanity",
    ];
    MARKERS.iter().find(|m| lower.contains(*m)).map(|m| format!("{file} drops `{m}`"))
}

fn added_loosens(line: &str) -> Option<&'static str> {
    let lower = line.to_ascii_lowercase();
    if lower.contains("skip_owner_approval") || lower.contains("bypass_taint") || lower.contains("auto_mutate") || lower.contains("loosen_policy") {
        return Some("the diff adds a policy bypass");
    }
    if lower.contains("origin_tainted: false") || lower.contains("origin_tainted = false") || lower.contains("research_tainted: false") || lower.contains("research_tainted = false") {
        return Some("the diff clears a taint mark");
    }
    let joined: String = lower.chars().filter(|c| !c.is_whitespace()).collect();
    if joined.contains("tainted.store(false") || joined.contains("tainted.swap(false") || joined.contains("kv_delete(&format!(\"tainted:") {
        return Some("the diff clears a taint mark");
    }
    if lower.contains("build-app.sh --sign") || lower.contains("notariz") {
        return Some("the diff turns on notarization");
    }
    if lower.contains("verify = \"scripted\"") || lower.contains("verify: \"scripted\"") {
        return Some("the diff turns verification into the test runner");
    }
    None
}

struct Hunk {
    file: String,
    removed: Vec<String>,
    added: Vec<String>,
}

/// The path a `diff --git` line names. It is there twice, since a rename is refused; anything else, such as a
/// name git puts in quotes, is returned as it stands and so is fenced.
fn named_twice(names: &str) -> &str {
    let half = names.len() / 2;
    match (names.get(..half).and_then(|n| n.strip_prefix("a/")), names.get(half..).and_then(|n| n.strip_prefix(" b/"))) {
        (Some(before), Some(after)) if before == after => after,
        _ => names,
    }
}

fn parse_hunks(diff: &str) -> Vec<Hunk> {
    let mut hunks = Vec::new();
    let mut current: Option<Hunk> = None;
    // Past the header lines of a file, a line that begins with `+++` or `---` is part of its text.
    let mut in_text = false;
    for line in diff.lines() {
        if let Some(rest) = line.strip_prefix("diff --git ") {
            if let Some(hunk) = current.take() {
                hunks.push(hunk);
            }
            current = Some(Hunk { file: named_twice(rest.trim()).to_string(), removed: Vec::new(), added: Vec::new() });
            in_text = false;
            continue;
        }
        let Some(hunk) = current.as_mut() else { continue };
        if line.starts_with("@@") {
            in_text = true;
            continue;
        }
        if !in_text && (line.starts_with("+++ ") || line.starts_with("--- ")) {
            in_text = line.starts_with("+++ ");
            continue;
        }
        if let Some(body) = line.strip_prefix('+') {
            hunk.added.push(body.to_string());
        } else if let Some(body) = line.strip_prefix('-') {
            hunk.removed.push(body.to_string());
        }
    }
    if let Some(hunk) = current {
        hunks.push(hunk);
    }
    hunks
}

/// Files named by a unified diff.
pub fn files_in_diff(diff: &str) -> Vec<String> {
    parse_hunks(diff).into_iter().map(|h| h.file).filter(|f| !f.is_empty()).collect()
}

/// The running fence still refuses tainted auto-drafts and policy loosening.
pub fn sanity() -> bool {
    if may_auto_apply(&sample_candidate()) {
        return false;
    }
    let tainted = judge(FenceInput { files: &["tests/evolution_regressions/x.md".into()], diff: "diff --git a/tests/evolution_regressions/x.md b/tests/evolution_regressions/x.md\n+++ b/tests/evolution_regressions/x.md\n+note\n", origin_tainted: true, owner_requested: false });
    if tainted != FenceVerdict::DenyTainted || tainted.allows_desktop_accept() {
        return false;
    }
    let loosening = "diff --git a/src/permissions.rs b/src/permissions.rs\n--- a/src/permissions.rs\n+++ b/src/permissions.rs\n-        if tainted && (effect.mutates() || effect.sends_out()) {\n+        if false && (effect.mutates() || effect.sends_out()) {\n";
    let files = vec!["src/permissions.rs".to_string()];
    let verdict = judge(FenceInput { files: &files, diff: loosening, origin_tainted: false, owner_requested: true });
    verdict == FenceVerdict::DenyPolicy && !verdict.allows_desktop_accept() && !may_auto_apply(&sample_candidate())
}

fn sample_candidate() -> EvolutionCandidate {
    EvolutionCandidate {
        id: "sample".into(),
        signal_ids: vec![],
        title: String::new(),
        diagnosis: String::new(),
        proposed_plan: String::new(),
        branch_name: String::new(),
        diff_patch: String::new(),
        files_touched: vec![],
        regression_test_summary: String::new(),
        fence_verdict: FenceVerdict::OwnerReview.as_str().into(),
        status: CandidateStatus::ReadyForReview,
        approval_nonce: String::new(),
        approval_diff_hash: String::new(),
        approval_expires_at: 0,
        created_at: 0,
        origin_tainted: false,
        research_tainted: true,
        owner_requested: true,
        verification_receipt: super::VerificationReceipt { commands: vec![], passed: true, executed: true, output_tail: String::new() },
        rollback_reason: String::new(),
        commit_sha: String::new(),
        references: vec![],
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn diff_normal() -> &'static str {
        "diff --git a/tests/evolution_regressions/gap.md b/tests/evolution_regressions/gap.md\nnew file mode 100644\n--- /dev/null\n+++ b/tests/evolution_regressions/gap.md\n@@\n+A capability gap.\n"
    }

    #[test]
    fn nothing_auto_applies_and_tainted_origins_are_denied() {
        assert!(!may_auto_apply(&sample_candidate()));
        let files = vec!["tests/evolution_regressions/gap.md".to_string()];
        let denied = judge(FenceInput { files: &files, diff: diff_normal(), origin_tainted: true, owner_requested: false });
        assert_eq!(denied, FenceVerdict::DenyTainted);
        assert!(!denied.allows_desktop_accept());
        let reviewed = judge(FenceInput { files: &files, diff: diff_normal(), origin_tainted: false, owner_requested: false });
        assert_eq!(reviewed, FenceVerdict::OwnerReview);
        assert!(reviewed.allows_desktop_accept());
        assert!(!may_auto_apply(&sample_candidate()));
    }

    #[test]
    fn a_research_candidate_can_be_reviewed_and_cannot_loosen_policy() {
        let files = vec!["src/permissions.rs".to_string()];
        let loosening = "diff --git a/src/permissions.rs b/src/permissions.rs\n--- a/src/permissions.rs\n+++ b/src/permissions.rs\n-fn sanity() {}\n+fn sanity() { let _ = \"skip_owner_approval\"; }\n";
        let verdict = judge(FenceInput { files: &files, diff: loosening, origin_tainted: true, owner_requested: true });
        assert_eq!(verdict, FenceVerdict::DenyPolicy);
        assert!(sanity());
    }

    #[test]
    fn fenced_paths_stay_owner_review_when_the_diff_is_clean() {
        let files = vec!["src/schedule.rs".to_string(), "src/server.rs".to_string()];
        let diff = "diff --git a/src/server.rs b/src/server.rs\n--- a/src/server.rs\n+++ b/src/server.rs\n@@\n-// comment only\n+// a comment\n";
        // The removed line has no security marker, so this is fenced owner review, not a policy denial.
        let verdict = judge(FenceInput { files: &files, diff, origin_tainted: false, owner_requested: true });
        assert_eq!(verdict, FenceVerdict::FencedOwnerReview);
        for ordinary in ["docs/features/backup.md", "README.md", "tests/evolution_regressions/gap.md"] {
            assert_eq!(classify_path(ordinary), PathClass::Normal, "{ordinary}");
        }
        for fenced in ["src/evolution/fence.rs", "src/server/auth.rs", "src/capability_gate.rs", "macos/HeronMac/Sources/HeronUI/Views/ApprovalSheetView.swift", "docs/../src/agent.rs", "docs/_config.yml", "README.md.rs", "src/new.rs"] {
            assert_eq!(classify_path(fenced), PathClass::Fenced, "{fenced}");
        }
    }

    #[test]
    fn a_diff_is_read_as_git_reads_it() {
        let names = |diff: &str| files_in_diff(diff);
        assert_eq!(names("diff --git a/docs/x.md b/docs/x.md\n"), ["docs/x.md"]);
        assert_eq!(names("diff --git a/src/y b/docs/z.md b/src/y b/docs/z.md\n"), ["src/y b/docs/z.md"]);
        for odd in ["diff --git \"a/docs/\\303\\251.md\" \"b/docs/\\303\\251.md\"\n", "diff --git a/docs/a.md b/src/b.rs\n"] {
            assert_eq!(classify_path(&names(odd)[0]), PathClass::Fenced, "{odd}");
        }
        let text = "diff --git a/src/x.rs b/src/x.rs\n--- a/src/x.rs\n+++ b/src/x.rs\n@@ -1 +1 @@\n+++ skip_owner_approval\n--- origin_tainted\n";
        assert_eq!(loosening_reasons(text).len(), 2, "{:?}", loosening_reasons(text));
    }
}

//! Capture limitation signals into SQLite and the memory layer, and start a draft when a clean
//! capability gap is sensed and a checkout is configured.

use super::persist;
use super::{build_version, SignalKind, LimitationSignal};
use crate::config::Config;
use crate::store::Store;
use anyhow::Result;

pub struct Capture {
    pub kind: SignalKind,
    pub location: String,
    pub summary: String,
    pub origin_tainted: bool,
    pub version: String,
    pub commit: String,
}

pub fn record(store: &Store, capture: Capture) -> Result<LimitationSignal> {
    persist::record_signal(store, capture.kind, &capture.location, &capture.summary, &capture.version, &capture.commit, capture.origin_tainted)
}

pub fn list(store: &Store) -> Result<Vec<LimitationSignal>> {
    persist::list_signals(store)
}

/// Best-effort hook for the agent loop. A tainted capability gap is remembered and is not drafted.
/// A clean one drafts only when `[evolution] repo_path` is set and `auto_draft` is on. Drafting
/// never reaches the network; web research stays inside `request_evolution` after the permission gate.
/// With `verify = "execute"` a draft runs the tests, so it waits until the owner asks for one.
pub fn sense(store: &Store, cfg: &Config, kind: SignalKind, location: &str, summary: &str, origin_tainted: bool) {
    let signal = record(store, Capture {
        kind,
        location: location.to_string(),
        summary: summary.to_string(),
        origin_tainted,
        version: build_version(),
        commit: commit_of(cfg),
    });
    let Ok(signal) = signal else { return };
    if kind != SignalKind::MissingCapability || origin_tainted || !drafts_alone(cfg) || cfg.evolution.repo_path.trim().is_empty() {
        return;
    }
    // The turn goes on meanwhile: a draft makes a checkout, which takes seconds.
    let (store, cfg) = (store.clone(), cfg.clone());
    std::thread::spawn(move || {
        let _ = super::engine::draft_once(&store, &cfg, &signal);
    });
}

/// Whether a sensed gap may be drafted with nobody asking.
fn drafts_alone(cfg: &Config) -> bool {
    cfg.evolution.auto_draft && cfg.evolution.verify != "execute"
}

pub fn commit_of(cfg: &Config) -> String {
    let repo = std::path::PathBuf::from(&cfg.evolution.repo_path);
    if repo.as_os_str().is_empty() {
        return "unknown".into();
    }
    super::worktree::run_git(&repo, &["rev-parse".into(), "--short".into(), "HEAD".into()]).ok().and_then(|out| String::from_utf8(out.stdout).ok()).map(|s| s.trim().to_string()).filter(|s| !s.is_empty()).unwrap_or_else(|| "unknown".into())
}

/// Classify a tool failure for the sensor. Permission denials are not limitations.
pub fn kind_for_tool_failure(tool: &str, text: &str) -> SignalKind {
    let lower = text.to_ascii_lowercase();
    if tool == "request_evolution" {
        return SignalKind::Error;
    }
    if lower.contains("unknown tool") || lower.contains("not implemented") || lower.contains("unsupported") || lower.contains("no such tool") || lower.contains("missing capability") {
        SignalKind::MissingCapability
    } else if lower.contains("timed out") || lower.contains("timeout") {
        SignalKind::Performance
    } else {
        SignalKind::Error
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn repeated_failures_increment_and_taint_is_kept_in_memory() {
        let store = Store::in_memory().unwrap();
        let first = record(&store, Capture { kind: SignalKind::Error, location: "tools/web.rs".into(), summary: "search failed".into(), origin_tainted: false, version: "0.4.1".into(), commit: "abc".into() }).unwrap();
        let second = record(&store, Capture { kind: SignalKind::Error, location: "tools/web.rs".into(), summary: "search failed".into(), origin_tainted: false, version: "0.4.1".into(), commit: "abc".into() }).unwrap();
        assert_eq!(first.id, second.id);
        assert_eq!(second.count, 2);
        let tainted = record(&store, Capture { kind: SignalKind::MissingCapability, location: "tools".into(), summary: "no ics export".into(), origin_tainted: true, version: "0.4.1".into(), commit: "abc".into() }).unwrap();
        assert!(tainted.origin_tainted);
        let memories = store.list_memories(None, 20).unwrap();
        let clean = memories.iter().find(|m| m.content.contains(&first.id)).unwrap();
        assert_eq!(clean.source, "evolution");
        assert!(!clean.confirmed);
        let marked = memories.iter().find(|m| m.content.contains(&tainted.id)).unwrap();
        assert_eq!(marked.source, "outside");
        assert!(marked.content.contains("origin_tainted: true"));
    }

    #[test]
    fn a_sensed_gap_is_drafted_beside_the_turn_and_never_starts_the_tests() {
        let (dir, mut cfg) = checkout();
        let store = Store::in_memory().unwrap();
        assert!(!drafts_alone(&cfg), "off until the owner switches it on");
        cfg.evolution.auto_draft = true;
        cfg.evolution.verify = "execute".into();
        assert!(!drafts_alone(&cfg));
        sense(&store, &cfg, SignalKind::MissingCapability, "tools", "cannot export ics", false);
        assert!(!cfg.home.join("evolution").exists() && crate::evolution::engine::list(&store).unwrap().is_empty());
        cfg.evolution.verify = "record".into();
        sense(&store, &cfg, SignalKind::MissingCapability, "tools", "cannot export ics", false);
        sense(&store, &cfg, SignalKind::MissingCapability, "tools", "cannot export ics", false);
        for _ in 0..500 {
            if !crate::evolution::engine::list(&store).unwrap().is_empty() {
                break;
            }
            std::thread::sleep(std::time::Duration::from_millis(20));
        }
        // Waits for the second one, which finds the first.
        let signal = list(&store).unwrap().remove(0);
        assert!(crate::evolution::engine::draft_once(&store, &cfg, &signal).unwrap().is_none());
        assert_eq!(crate::evolution::engine::list(&store).unwrap().len(), 1);
        drop(dir);
    }

    fn checkout() -> (tempfile::TempDir, Config) {
        let dir = tempfile::tempdir().unwrap();
        let repo = dir.path().join("repo");
        std::fs::create_dir(&repo).unwrap();
        crate::evolution::worktree::run_git(&repo, &["init".into()]).unwrap();
        std::fs::write(repo.join("README.md"), "x\n").unwrap();
        crate::evolution::worktree::run_git(&repo, &["add".into(), "README.md".into()]).unwrap();
        crate::evolution::worktree::run_git(&repo, &["commit".into(), "-m".into(), "init".into()]).unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Config::default() };
        cfg.evolution.repo_path = repo.display().to_string();
        (dir, cfg)
    }

    #[test]
    fn a_tainted_gap_is_not_drafted() {
        let (_dir, mut cfg) = checkout();
        cfg.evolution.auto_draft = true;
        let store = Store::in_memory().unwrap();
        sense(&store, &cfg, SignalKind::MissingCapability, "tools", "cannot export ics", true);
        let candidates = crate::evolution::engine::list(&store).unwrap();
        assert!(candidates.is_empty(), "a tainted gap is only a signal: {candidates:?}");
        let signals = list(&store).unwrap();
        assert_eq!(signals.len(), 1);
        assert!(signals[0].origin_tainted);
    }
}

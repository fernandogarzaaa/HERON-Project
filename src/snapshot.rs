//! A whole-run snapshot of the Mac volume. It uses APFS, through `tmutil`,
//! and only when the owner has turned it on. The command is fixed. The run id
//! is not an argument, so it cannot change what is executed. Off a Mac, nothing
//! is started.

use anyhow::{bail, Result};

pub const PROGRAM: &str = "/usr/bin/tmutil";

/// How long a run waits for its snapshot.
pub const PATIENCE: std::time::Duration = std::time::Duration::from_secs(20);

/// How long one snapshot counts for the runs after it.
const COVERS: std::time::Duration = std::time::Duration::from_secs(300);

static LAST: std::sync::Mutex<Option<std::time::Instant>> = std::sync::Mutex::new(None);

/// Whether a run starting at `now` takes a snapshot. A yes counts as taking it, until `failed` says otherwise.
pub fn due(now: std::time::Instant) -> bool {
    due_after(&mut LAST.lock().unwrap_or_else(|e| e.into_inner()), now)
}

fn due_after(last: &mut Option<std::time::Instant>, now: std::time::Instant) -> bool {
    let due = last.is_none_or(|at| now.saturating_duration_since(at) >= COVERS);
    if due {
        *last = Some(now);
    }
    due
}

/// The snapshot a run at `at` was to take was not taken, so the next run tries again. Off a Mac there
/// is nothing to try.
pub fn failed(at: std::time::Instant) {
    if cfg!(target_os = "macos") {
        forget(&mut LAST.lock().unwrap_or_else(|e| e.into_inner()), at);
    }
}

fn forget(last: &mut Option<std::time::Instant>, at: std::time::Instant) {
    // One taken since then still counts.
    if *last == Some(at) {
        *last = None;
    }
}

pub fn arguments() -> Vec<String> {
    vec!["localsnapshot".to_string()]
}

/// Take the snapshot. `runner` is called only on macOS, and only with the fixed command.
pub fn take(run_id: &str, runner: &dyn Fn(&str, &[String]) -> Result<String>) -> Result<String> {
    let run_id = run_id
        .chars()
        .filter(|c| !c.is_control())
        .take(80)
        .collect::<String>();
    if !cfg!(target_os = "macos") {
        bail!("a whole-run snapshot uses APFS and is only taken on a Mac");
    }
    let args = arguments();
    let output = runner(PROGRAM, &args)?;
    let line = output.lines().next().unwrap_or("").trim();
    let line: String = line.chars().filter(|c| !c.is_control()).take(200).collect();
    if line.is_empty() {
        bail!("tmutil did not report a snapshot");
    }
    Ok(format!("{run_id} {line}"))
}

/// The real `tmutil`. Tests do not call this.
pub fn run_tmutil(program: &str, args: &[String]) -> Result<String> {
    if program != PROGRAM || args != arguments().as_slice() {
        bail!("a snapshot can only run tmutil localsnapshot");
    }
    let output = std::process::Command::new(program).args(args).output()?;
    let text = String::from_utf8_lossy(&output.stdout).to_string();
    if output.status.success() {
        Ok(text)
    } else {
        let err = String::from_utf8_lossy(&output.stderr);
        bail!(
            "tmutil failed: {}",
            err.chars()
                .filter(|c| !c.is_control())
                .take(200)
                .collect::<String>()
        );
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_snapshot_covers_the_runs_right_after_it() {
        let start = std::time::Instant::now();
        let mut last = None;
        assert!(due_after(&mut last, start));
        assert!(!due_after(&mut last, start + COVERS / 2));
        assert!(due_after(&mut last, start + COVERS));
        // One that failed covers nothing, and does not undo a later one.
        forget(&mut last, start + COVERS);
        assert!(due_after(&mut last, start + COVERS * 3 / 2));
        forget(&mut last, start + COVERS);
        assert!(!due_after(&mut last, start + COVERS * 2));
    }

    #[test]
    fn the_snapshot_command_is_fixed_and_is_not_started_off_a_mac() {
        assert_eq!(arguments(), vec!["localsnapshot".to_string()]);
        if cfg!(target_os = "macos") {
            let note = take("run-1", &|program, args| {
                assert_eq!((program, args), (PROGRAM, arguments().as_slice()));
                Ok("Created local snapshot with date: 2026-12-06".into())
            })
            .unwrap();
            assert!(note.starts_with("run-1 "));
            assert!(note.contains("local snapshot"));
        } else {
            let err = take("run-1", &|_program, _args| Ok("should not run".into())).unwrap_err();
            assert!(err.to_string().contains("APFS"), "{err}");
        }
    }
}

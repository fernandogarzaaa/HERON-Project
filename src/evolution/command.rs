//! Programs a self-change runs: git, the tests and the app build. Each has a time limit, and one
//! that passes it is stopped together with everything it started. They run on a thread of their own,
//! so Heron keeps answering meanwhile.

use anyhow::{bail, Context, Result};
use std::io::Read;
use std::process::{Child, Command, ExitStatus, Output, Stdio};
use std::sync::mpsc::{channel, Receiver};
use std::time::{Duration, Instant};

pub const GIT: Duration = Duration::from_secs(10 * 60);
pub const TESTS: Duration = Duration::from_secs(60 * 60);
pub const BUILD: Duration = Duration::from_secs(2 * 60 * 60);
/// How long a new build may take to say its version.
pub const OPENS: Duration = Duration::from_secs(60);

/// What the program left running may hold its output open. That is waited for this long.
const LAST_WORDS: Duration = Duration::from_secs(5);

/// Run `command` to its end and return what it wrote, or stop it after `limit`.
pub fn output_within(command: &mut Command, limit: Duration) -> Result<Output> {
    let name = command.get_program().to_string_lossy().to_string();
    command.stdin(Stdio::null()).stdout(Stdio::piped()).stderr(Stdio::piped());
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(command, 0);
    let mut child = command.spawn().with_context(|| format!("running {name}"))?;
    let group = child.id();
    let (stdout, stderr) = (collect(child.stdout.take()), collect(child.stderr.take()));
    let Some(status) = wait_within(&mut child, limit)? else {
        crate::cli_llm::kill_group(group);
        let _ = child.kill();
        let _ = child.wait();
        bail!("{name} did not finish within {} and was stopped", spoken(limit));
    };
    let until = Instant::now() + LAST_WORDS;
    let take = |from: Receiver<Vec<u8>>| {
        from.recv_timeout(until.saturating_duration_since(Instant::now())).unwrap_or_else(|_| {
            // Something it started still holds the pipe, so the group still exists.
            crate::cli_llm::kill_group(group);
            from.recv_timeout(Duration::from_secs(1)).unwrap_or_default()
        })
    };
    Ok(Output { status, stdout: take(stdout), stderr: take(stderr) })
}

fn wait_within(child: &mut Child, limit: Duration) -> Result<Option<ExitStatus>> {
    let until = Instant::now() + limit;
    let mut pause = Duration::from_millis(2);
    loop {
        if let Some(status) = child.try_wait()? {
            return Ok(Some(status));
        }
        if Instant::now() >= until {
            return Ok(None);
        }
        std::thread::sleep(pause);
        pause = (pause * 2).min(Duration::from_millis(250));
    }
}

fn collect(pipe: Option<impl Read + Send + 'static>) -> Receiver<Vec<u8>> {
    let (send, receive) = channel();
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(mut pipe) = pipe {
            let _ = pipe.read_to_end(&mut bytes);
        }
        let _ = send.send(bytes);
    });
    receive
}

fn spoken(limit: Duration) -> String {
    match limit.as_secs() {
        s if s >= 120 => format!("{} minutes", s / 60),
        s => format!("{s} seconds"),
    }
}

/// Do `work` on a thread of its own. It goes on to its end when nobody waits for it any more, and it
/// does not hold up Heron when it quits.
pub async fn off_the_runtime<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> Result<T> {
    let (send, receive) = tokio::sync::oneshot::channel();
    std::thread::Builder::new().name("evolution".into()).spawn(move || {
        let _ = send.send(work());
    })?;
    receive.await.context("the work on this change stopped early")
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;

    fn sh(script: &str) -> Command {
        let mut command = Command::new("sh");
        command.args(["-c", script]);
        command
    }

    #[test]
    fn a_program_that_ends_in_time_gives_its_output_and_status() {
        let out = output_within(&mut sh("echo out; echo err >&2; exit 3"), GIT).unwrap();
        assert_eq!((out.status.code(), out.stdout.as_slice(), out.stderr.as_slice()), (Some(3), &b"out\n"[..], &b"err\n"[..]));
    }

    #[test]
    fn a_program_that_hangs_is_stopped_with_what_it_started() {
        let dir = tempfile::tempdir().unwrap();
        let late = dir.path().join("late");
        let started = Instant::now();
        let script = format!("(sleep 2; echo x > '{}') & wait", late.display());
        let err = output_within(&mut sh(&script), Duration::from_millis(300)).unwrap_err();
        assert!(err.to_string().contains("was stopped"), "{err}");
        assert!(started.elapsed() < Duration::from_secs(2));
        std::thread::sleep(Duration::from_millis(2500));
        assert!(!late.exists(), "what it started was stopped too");
    }

    #[tokio::test]
    async fn heron_keeps_answering_while_a_change_is_worked_on() {
        // One thread runs this test, so it could not tick if the work were done on it.
        let work = off_the_runtime(|| output_within(&mut sh("sleep 1"), GIT).unwrap().status.success());
        let ticks = async {
            let mut n = 0;
            loop {
                tokio::time::sleep(Duration::from_millis(20)).await;
                n += 1;
                if n == 5 {
                    break n;
                }
            }
        };
        let (done, n) = tokio::join!(work, async { (ticks.await, Instant::now()) });
        assert!(done.unwrap() && n.0 == 5 && n.1.elapsed() > Duration::from_millis(500));
    }
}

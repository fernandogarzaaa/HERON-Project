//! How the login item and an open Heron take turns.
//!
//! The login item (`heron daemon`, see [`crate::service`]) is there for the time when Heron is closed.
//! Much of what runs in the background needs the app's own core, so while Heron is open the login item
//! steps back:
//!
//! - A server holds `window.lock`, shared, for as long as it runs.
//! - The login item holds `helper.lock` while it works. The file names its process.
//! - A server that starts finds the login item and wakes it. The login item starts nothing new, lets
//!   what runs come to its end, and exits. launchd starts it again at once.
//! - Started, the login item first waits for `window.lock`, before it opens the database. It needs no
//!   processor time there, and an update may change the data meanwhile.
//!
//! The login item of Heron 0.4.2 and before does none of this, and an update leaves it running: launchd
//! starts the new one only when the old one ends. So a server that starts ends it, but only between two
//! pieces of work (see [`retire`]).
//!
//! The operating system lets go of both locks when a process ends, however it ends. A `heron daemon`
//! someone runs in a terminal is not the login item: nothing would start it again, so it stays.

use std::fs::{File, OpenOptions};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

const WINDOW: &str = "window.lock";
const HELPER: &str = "helper.lock";

/// How long a server that starts waits for an idle login item to exit.
pub const HANDOVER_WAIT: Duration = Duration::from_secs(3);

fn open(home: &Path, name: &str) -> std::io::Result<File> {
    OpenOptions::new().create(true).truncate(false).read(true).write(true).open(home.join(name))
}

/// A lock that is let go explicitly: a child between `fork` and `exec` holds a copy of the file.
pub struct Held(File);

impl Drop for Held {
    fn drop(&mut self) {
        let _ = self.0.unlock();
    }
}

/// A server on this home. Keep it for as long as the server runs.
pub struct Window {
    _open: Option<Held>,
    /// The login item was still finishing a job when this server started.
    pub helper_finishing: bool,
}

/// Say that a server is open, and have the login item step back. Call it before the database opens.
pub fn open_window(home: &Path, wait: Duration) -> Window {
    let held = open(home, WINDOW).and_then(|f| f.lock_shared().map(|()| Held(f)));
    if let Err(e) = &held {
        eprintln!("heron: the login item could not be told that Heron is open: {e}");
        return Window { _open: None, helper_finishing: false };
    }
    let until = Instant::now() + wait;
    let mut woken = false;
    while helper_works(home) {
        if !woken {
            woken = wake_helper(home);
        }
        if Instant::now() >= until {
            return Window { _open: held.ok(), helper_finishing: true };
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    Window { _open: held.ok(), helper_finishing: !replace_older(home, wait) }
}

/// How long an update of the data waits for a job of the login item from before the update.
#[cfg(unix)]
const LONGEST_JOB: Duration = Duration::from_secs(30 * 60);

/// End a login item that does not know how to step back. False when it is still finishing a job; it is
/// then ended right after that.
#[cfg(unix)]
fn replace_older(home: &Path, wait: Duration) -> bool {
    let older = |home: &Path| crate::service::running_login_item(home).filter(|pid| helper_pid(home) != Some(*pid));
    let Some(pid) = older(home) else { return true };
    // The data is not upgraded under it, so there is nothing to do but wait.
    let upgrade = crate::store::needs_upgrade(&home.join("heron.db"));
    let (began, mut said) = (Instant::now(), None::<Instant>);
    let limit = if upgrade { LONGEST_JOB } else { wait };
    while retire(home, pid) == Retired::Busy {
        if began.elapsed() >= limit {
            let home = home.to_path_buf();
            std::thread::spawn(move || {
                while older(&home).is_some_and(|pid| retire(&home, pid) == Retired::Busy) {
                    std::thread::sleep(Duration::from_secs(5));
                }
            });
            return false;
        }
        // The Mac app takes a core that says nothing for a long time for one that hangs.
        if upgrade && said.is_none_or(|at| at.elapsed() > Duration::from_secs(30)) {
            said = Some(Instant::now());
            eprintln!("heron: waiting for a scheduled job to finish before the update is completed.");
        }
        std::thread::sleep(Duration::from_millis(if upgrade { 3000 } else { 500 }));
    }
    true
}

#[cfg(not(unix))]
fn replace_older(_home: &Path, _wait: Duration) -> bool {
    true
}

#[cfg(unix)]
#[derive(Debug, PartialEq, Eq)]
pub enum Retired {
    Ended,
    /// It is in the middle of something, and goes on with it.
    Busy,
}

/// End the background Heron `pid` of this home if it is between two pieces of work. It is halted while
/// that is looked up, so it cannot begin a job in between: a job it had not claimed stays due.
#[cfg(unix)]
pub fn retire(home: &Path, pid: i32) -> Retired {
    // SAFETY: these calls only send a signal to a process of this user.
    let signal = |signal| unsafe { libc::kill(pid, signal) == 0 };
    if !signal(libc::SIGSTOP) {
        return Retired::Ended;
    }
    // The signal reaches every thread within a moment.
    std::thread::sleep(Duration::from_millis(100));
    // What cannot be read counts as work.
    if is_busy(home).unwrap_or(true) {
        signal(libc::SIGCONT);
        return Retired::Busy;
    }
    signal(libc::SIGKILL);
    let until = Instant::now() + Duration::from_secs(5);
    while is_locked(home, "background.lock") && Instant::now() < until {
        std::thread::sleep(Duration::from_millis(20));
    }
    Retired::Ended
}

#[cfg(unix)]
fn is_busy(home: &Path) -> anyhow::Result<bool> {
    let db = home.join("heron.db");
    if db.is_file() && crate::store::working_processes(&db)?.iter().any(|proc| proc.as_ref().is_none_or(|proc| !crate::journal::Lease::is_dead(home, proc))) {
        return Ok(true);
    }
    let messages = home.join("channels.db");
    Ok(is_locked(home, "telegram.lock") && messages.is_file() && crate::channel::ChannelStore::is_answering(&messages)?)
}

/// Whether some process holds the lock on this file.
fn is_locked(home: &Path, name: &str) -> bool {
    let Ok(file) = OpenOptions::new().read(true).write(true).open(home.join(name)) else { return false };
    match file.try_lock() {
        Ok(()) => {
            let _ = file.unlock();
            false
        }
        Err(e) => matches!(e, std::fs::TryLockError::WouldBlock),
    }
}

/// The login item that last said it can step back.
#[cfg(unix)]
fn helper_pid(home: &Path) -> Option<i32> {
    std::fs::read_to_string(home.join(HELPER)).ok()?.trim().parse().ok().filter(|pid| *pid > 1)
}

/// Whether a login item that knows how to step back is at work.
fn helper_works(home: &Path) -> bool {
    is_locked(home, HELPER)
}

/// `SIGWINCH`, because a process that does not listen for it ignores it: a number left in the file by a
/// login item that crashed can never end another program.
#[cfg(unix)]
fn wake_helper(home: &Path) -> bool {
    let Some(pid) = helper_pid(home) else { return false };
    // SAFETY: sends a signal that is ignored by default.
    unsafe { libc::kill(pid, libc::SIGWINCH) == 0 }
}

#[cfg(not(unix))]
fn wake_helper(_home: &Path) -> bool {
    false
}

/// Whether launchd started this process as Heron's login item, and so starts it again when it exits.
pub fn is_login_item() -> bool {
    cfg!(unix) && std::env::var("XPC_SERVICE_NAME").is_ok_and(|name| name == crate::service::LABEL)
}

/// The login item at work.
#[cfg(unix)]
pub struct Helper {
    _works: Held,
    woken: tokio::signal::unix::Signal,
}

#[cfg(unix)]
impl Helper {
    /// Wait until no server is open on this home, then start to work.
    pub async fn begin(home: &Path) -> std::io::Result<Helper> {
        // Before the file names this process: whoever reads it may send the signal at once.
        let woken = tokio::signal::unix::signal(tokio::signal::unix::SignalKind::window_change())?;
        let home = home.to_path_buf();
        // Also before it waits, so that nobody takes it for a login item that cannot step back.
        std::fs::write(home.join(HELPER), format!("{}\n", std::process::id()))?;
        let works = tokio::task::spawn_blocking(move || {
            loop {
                let window = open(&home, WINDOW)?;
                window.lock()?;
                let _ = window.unlock();
                let file = open(&home, HELPER)?;
                file.lock()?;
                let works = Held(file);
                // One that opened since then may have looked for the login item before it was there.
                if !window_is_open(&home)? {
                    return std::io::Result::Ok(works);
                }
            }
        }).await.map_err(std::io::Error::other)??;
        Ok(Helper { _works: works, woken })
    }

    /// Ends when a server has opened.
    pub async fn window_opened(&mut self) {
        if self.woken.recv().await.is_none() {
            std::future::pending::<()>().await;
        }
    }
}

#[cfg(unix)]
fn window_is_open(home: &Path) -> std::io::Result<bool> {
    let file = open(home, WINDOW)?;
    match file.try_lock() {
        Ok(()) => {
            let _ = file.unlock();
            Ok(false)
        }
        Err(std::fs::TryLockError::WouldBlock) => Ok(true),
        Err(std::fs::TryLockError::Error(e)) => Err(e),
    }
}

/// What a Heron is doing in the background right now, so that the login item leaves between two
/// pieces of work and never in the middle of one.
#[derive(Default)]
pub struct Turns {
    state: Mutex<State>,
    ended: tokio::sync::Notify,
}

#[derive(Default)]
struct State {
    running: usize,
    leaving: bool,
    closed: bool,
}

/// One piece of background work, for as long as it runs.
pub struct Turn(Arc<Turns>);

impl Drop for Turn {
    fn drop(&mut self) {
        self.0.state().running -= 1;
        self.0.ended.notify_one();
    }
}

impl Turns {
    fn state(&self) -> std::sync::MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Begin work of Heron's own, such as a scheduled job. None once this Heron is leaving: what is due
    /// stays due for the next one.
    pub fn begin(self: &Arc<Self>) -> Option<Turn> {
        self.take(|s| s.leaving)
    }

    /// Begin to handle what someone sent. Work that still runs may wait for just that answer, so this
    /// is None only when nothing runs any more.
    pub fn answer(self: &Arc<Self>) -> Option<Turn> {
        self.take(|s| s.closed)
    }

    fn take(self: &Arc<Self>, refused: impl Fn(&State) -> bool) -> Option<Turn> {
        let mut state = self.state();
        if refused(&state) {
            return None;
        }
        state.running += 1;
        Some(Turn(self.clone()))
    }

    /// Begin nothing new, and wait until nothing runs. Nothing begins after this returns.
    pub async fn leave(&self) {
        self.state().leaving = true;
        loop {
            {
                let mut state = self.state();
                if state.running == 0 {
                    state.closed = true;
                    return;
                }
            }
            self.ended.notified().await;
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn leaving_waits_for_what_runs_and_lets_nothing_new_begin() {
        let turns = Arc::new(Turns::default());
        let job = turns.begin().unwrap();
        let leaving = tokio::spawn({
            let turns = turns.clone();
            async move { turns.leave().await }
        });
        while turns.begin().is_some() {
            tokio::task::yield_now().await;
        }
        let reply = turns.answer().expect("an answer the job waits for still gets through");
        drop(job);
        tokio::time::sleep(Duration::from_millis(50)).await;
        assert!(!leaving.is_finished(), "a reply is still being written");
        drop(reply);
        tokio::time::timeout(Duration::from_secs(5), leaving).await.unwrap().unwrap();
        assert!(turns.begin().is_none() && turns.answer().is_none());
    }

    #[test]
    fn a_server_without_a_login_item_does_not_wait() {
        let dir = tempfile::tempdir().unwrap();
        // What a login item that crashed left behind.
        std::fs::write(dir.path().join(HELPER), "999999\n").unwrap();
        let began = Instant::now();
        let first = open_window(dir.path(), HANDOVER_WAIT);
        let second = open_window(dir.path(), HANDOVER_WAIT);
        assert!(!first.helper_finishing && !second.helper_finishing);
        assert!(began.elapsed() < Duration::from_secs(1));
    }
}

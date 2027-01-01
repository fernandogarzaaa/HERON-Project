//! Crash reports the owner can look at, copy, save or delete (docs/features/crash-reports.md).
//!
//! Off until the owner turns it on, and nothing here sends anything by itself: [`send`] sends the one
//! report the owner was shown, when they ask. While it is on, a panic leaves one small file in `<home>/crashes`. What a file may hold is the list of fields in [`Report`];
//! nothing else is written, and no field takes free text that could hold the owner's words.

use crate::config::Config;
use anyhow::{bail, Result};
use serde::{Deserialize, Serialize};
use std::panic::PanicHookInfo;
use std::path::{Path, PathBuf};
use std::sync::{mpsc, OnceLock};
use std::time::{Duration, Instant, SystemTime};

/// The newest reports that are kept.
const KEEP: usize = 20;
const KEEP_FOR: Duration = Duration::from_secs(30 * 24 * 3600);
/// The longest a panicking thread waits for its report to be written.
const WRITE_WAIT: Duration = Duration::from_secs(5);
const MAX_FUNCTIONS: usize = 40;
/// The thread that writes a report. A panic on it is not recorded, so one report never leads to another.
const WRITER: &str = "heron-crash-report";
/// Thread names that come from Heron or its runtime. Any other name is written as "other".
const THREADS: &[&str] = &["main", "heron-vault", "tokio-rt-worker", "tokio-runtime-worker"];
/// Functions of Rust's and tokio's machinery for running others. They are left out of a report.
const RUNTIME: &[&str] = &["tokio::", "std::panic", "std::rt::", "std::sys::", "std::thread::", "core::panic", "core::ops::function::", "core::pin::", "fn()", "dyn "];
/// The exit code of a Rust program whose main thread panicked. The panic hook recorded that already.
const PANIC_EXIT: i32 = 101;

const MESSAGE_LEFT_OUT: &str = "Left out, because it was put together while Heron ran and could hold your data.";
const NO_FUNCTIONS: &str = "This copy of Heron was built without function names, so there is no list of functions. The place above says where it went wrong.";

/// Everything a report can hold.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Report {
    what: What,
    heron_version: String,
    /// `release` or `debug`.
    build: String,
    os: String,
    os_version: String,
    cpu: String,
    /// To the hour, in UTC.
    when: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    running_for: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    thread: Option<String>,
    /// File, line and column in Heron's own source or in a library's.
    #[serde(skip_serializing_if = "Option::is_none")]
    place: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    message: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    functions: Option<Vec<String>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    functions_note: Option<String>,
    /// The signal or the exit code.
    #[serde(skip_serializing_if = "Option::is_none")]
    number: Option<i32>,
}

#[derive(Clone, Copy, PartialEq, Debug, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum What {
    /// An error inside Heron. Heron may have gone on.
    Panic,
    /// The system ended Heron with a signal.
    Signal,
    /// Heron ended with an exit code that is not 0.
    ExitCode,
}

impl Report {
    fn new(what: What) -> Report {
        Report {
            what,
            heron_version: env!("CARGO_PKG_VERSION").into(),
            build: if cfg!(debug_assertions) { "debug" } else { "release" }.into(),
            os: std::env::consts::OS.into(),
            os_version: os_version(),
            cpu: std::env::consts::ARCH.into(),
            when: chrono::Utc::now().format("%Y-%m-%d %H:00 UTC").to_string(),
            running_for: None,
            thread: None,
            place: None,
            message: None,
            functions: None,
            functions_note: None,
            number: None,
        }
    }
}

// ---------- recording ----------

/// This program's home folder, and when it started. Unset until [`start`].
static STARTED: OnceLock<(PathBuf, Instant)> = OnceLock::new();

/// From here on, a panic is recorded for this home when the owner has turned that on.
pub fn start(home: &Path) {
    let _ = STARTED.set((home.to_path_buf(), Instant::now()));
    let _ = prune(&folder(home), SystemTime::now());
}

/// The panic hook's part. It must not panic, and it does not wait longer than [`WRITE_WAIT`].
pub fn record_panic(info: &PanicHookInfo<'_>) {
    let Some((home, since)) = STARTED.get() else { return };
    let thread = std::thread::current();
    if thread.name() == Some(WRITER) {
        return;
    }
    // Only text that is fixed in the program is kept. Text put together at run time is a String.
    let message = info.payload().downcast_ref::<&'static str>().copied().unwrap_or(MESSAGE_LEFT_OUT);
    let place = info.location().map(|l| (l.file().to_string(), l.line(), l.column()));
    let name = thread.name().and_then(|n| THREADS.iter().find(|t| **t == n)).copied().unwrap_or("other");
    let running = running_for(since.elapsed());
    let trace = std::backtrace::Backtrace::force_capture();
    // The rest happens on a thread of its own: a second panic here would end the whole program, and
    // this thread may hold a lock that the rest needs.
    let (done, wait) = mpsc::channel();
    let write = move || {
        if enabled(home) {
            let functions = functions(&trace.to_string());
            let _ = save(home, &Report {
                running_for: Some(running.into()),
                thread: Some(name.into()),
                place: place.map(|(file, line, column)| format!("{}:{line}:{column}", source_file(&file))),
                message: Some(message.into()),
                functions_note: functions.is_none().then(|| NO_FUNCTIONS.into()),
                functions,
                ..Report::new(What::Panic)
            });
        }
        let _ = done.send(());
    };
    if std::thread::Builder::new().name(WRITER.into()).spawn(write).is_ok() {
        let _ = wait.recv_timeout(WRITE_WAIT);
    }
}

/// The Mac app's part: how the core before this one ended, which no panic hook can see. True when
/// it was recorded.
pub fn record_exit(home: &Path, what: What, number: i32) -> Result<bool> {
    let known = match what {
        What::Signal => (1..=64).contains(&number),
        What::ExitCode => (1..=255).contains(&number),
        What::Panic => false,
    };
    if !known {
        bail!("Not a signal or an exit code of a crash.");
    }
    if !enabled(home) || (what == What::ExitCode && number == PANIC_EXIT) {
        return Ok(false);
    }
    save(home, &Report { number: Some(number), ..Report::new(what) })?;
    Ok(true)
}

fn running_for(time: Duration) -> &'static str {
    match time.as_secs() {
        0..60 => "less than a minute",
        60..3600 => "less than an hour",
        3600..86400 => "less than a day",
        _ => "more than a day",
    }
}

/// A source file without the folders of the computer that built it: `src/agent.rs`,
/// `tokio-1.48.0/src/sync/mutex.rs`, `library/core/src/option.rs`. Only the file's name when the
/// folders are not known.
fn source_file(path: &str) -> String {
    let path = path.replace('\\', "/");
    // This file's own path starts with the same folders as every other file of Heron.
    let own = file!().replace('\\', "/");
    let root = own.strip_suffix("src/crash_reports.rs").unwrap_or("");
    let short = path.strip_prefix(root).unwrap_or(&path);
    if short.starts_with("src/") && !short.contains("..") {
        return short.into();
    }
    // <cargo home>/registry/src/<index>/<library>/..., and /rustc/<commit>/library/...
    let library = path.split_once("/registry/src/").or_else(|| path.split_once("/rustc/").filter(|(before, _)| before.is_empty()));
    if let Some((_, inside)) = library.and_then(|(_, rest)| rest.split_once('/')) {
        return inside.into();
    }
    path.rsplit('/').next().unwrap_or("").into()
}

/// The names of the functions in a printed backtrace, from where it went wrong outward. None when
/// this build has no names: what is left then are a few of the system's own.
fn functions(trace: &str) -> Option<Vec<String>> {
    let names: Vec<&str> = trace
        .lines()
        .map(str::trim)
        .filter(|l| !l.starts_with("at "))
        .map(|l| l.split_once(": ").filter(|(n, _)| n.bytes().all(|b| b.is_ascii_digit())).map_or(l, |(_, name)| name))
        .collect();
    // What comes first is the panic itself and this hook.
    let panicking = |n: &&str| ["core::panicking::", "std::panicking::begin_panic", "std::panic::panic_any"].iter().any(|p| n.starts_with(p)) || n.ends_with("rust_begin_unwind");
    let first = names.iter().rposition(panicking).map_or(0, |i| i + 1);
    // Rust's own names have "::" in them. None has a slash, so nothing that looks like a path gets in.
    let rust: Vec<&&str> = names[first..].iter().filter(|n| n.contains("::") && !n.contains(['/', '\\'])).collect();
    // The runtime's own steps between Heron's functions say nothing, and there are dozens of them.
    let telling = rust.iter().filter(|n| !RUNTIME.iter().any(|r| n.trim_start_matches(['<', '&']).starts_with(r)));
    (!rust.is_empty()).then(|| telling.take(MAX_FUNCTIONS).map(|n| n.to_string()).collect())
}

#[cfg(target_os = "macos")]
pub(crate) fn os_version() -> String {
    let text = std::fs::read_to_string("/System/Library/CoreServices/SystemVersion.plist").unwrap_or_default();
    let version = text.split_once("<key>ProductVersion</key>").and_then(|(_, rest)| rest.split_once("<string>")).and_then(|(_, rest)| rest.split_once("</string>"));
    plain(version.map_or("", |(v, _)| v))
}

#[cfg(windows)]
pub(crate) fn os_version() -> String {
    use std::os::windows::process::CommandExt;
    const CREATE_NO_WINDOW: u32 = 0x0800_0000;
    let out = std::process::Command::new("cmd").args(["/C", "ver"]).creation_flags(CREATE_NO_WINDOW).output().map(|o| String::from_utf8_lossy(&o.stdout).to_string()).unwrap_or_default();
    // Microsoft Windows [Version 10.0.22631.4317]; the words are in the owner's language.
    plain(out.split(|c: char| !c.is_ascii_digit() && c != '.').find(|p| p.contains('.')).unwrap_or(""))
}

#[cfg(not(any(target_os = "macos", windows)))]
pub(crate) fn os_version() -> String {
    let text = std::fs::read_to_string("/etc/os-release").unwrap_or_default();
    let field = |key: &str| text.lines().find_map(|l| l.strip_prefix(key)).unwrap_or("").trim_matches('"').to_string();
    plain(format!("{} {}", field("ID="), field("VERSION_ID=")).trim())
}

/// A version as the system gave it, if it looks like one.
fn plain(version: &str) -> String {
    let fine = !version.is_empty() && version.len() <= 40 && version.chars().all(|c| c.is_ascii_alphanumeric() || " .-_".contains(c));
    if fine { version.into() } else { "unknown".into() }
}

// ---------- the switch ----------

/// Whether the owner turned reports on. Read from the file each time, so turning it off in one
/// Heron counts in every other one at once. Off when the settings cannot be read.
pub fn enabled(home: &Path) -> bool {
    Config::read_saved(home).is_ok_and(|c| c.agent.crash_reports)
}

/// Turn reports on or off. Reports that are there stay until the owner deletes them or they get old.
pub fn set_enabled(home: &Path, on: bool) -> Result<()> {
    let before = Config::read_saved(home)?;
    let mut new = before.clone();
    new.agent.crash_reports = on;
    new.save_changes(&before, &["agent.crash_reports"])?;
    Ok(())
}

// ---------- the files ----------

/// One saved report.
#[derive(Debug, Serialize)]
pub struct Saved {
    pub id: String,
    /// What and when, in one line.
    pub title: String,
    /// The whole file, as it is.
    pub text: String,
}

fn folder(home: &Path) -> PathBuf {
    crate::test_isolation::refuse_real_data_dir(home);
    home.join("crashes")
}

fn save(home: &Path, report: &Report) -> Result<()> {
    use std::io::Write;
    let dir = folder(home);
    std::fs::create_dir_all(&dir)?;
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700))?;
    }
    let mut opts = std::fs::OpenOptions::new();
    opts.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        opts.mode(0o600);
    }
    let id = uuid::Uuid::new_v4().simple().to_string();
    let mut text = serde_json::to_string_pretty(report)?;
    text.push('\n');
    opts.open(dir.join(format!("{}.json", &id[..12])))?.write_all(text.as_bytes())?;
    prune(&dir, SystemTime::now())
}

/// The report files, newest first. No folder means no reports.
fn files(dir: &Path) -> Result<Vec<(SystemTime, PathBuf)>> {
    let entries = match std::fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(vec![]),
        Err(e) => return Err(e.into()),
    };
    let mut found: Vec<_> = entries
        .flatten()
        .filter(|e| e.path().extension().is_some_and(|x| x == "json") && e.file_type().is_ok_and(|t| t.is_file()))
        .filter_map(|e| Some((e.metadata().ok()?.modified().ok()?, e.path())))
        .collect();
    found.sort_by(|a, b| b.cmp(a));
    Ok(found)
}

fn prune(dir: &Path, now: SystemTime) -> Result<()> {
    for (i, (at, path)) in files(dir)?.into_iter().enumerate() {
        if i >= KEEP || now.duration_since(at).is_ok_and(|age| age > KEEP_FOR) {
            // Another Heron may have removed it first.
            let _ = std::fs::remove_file(path);
        }
    }
    Ok(())
}

/// The reports, newest first.
pub fn list(home: &Path) -> Result<Vec<Saved>> {
    let dir = folder(home);
    prune(&dir, SystemTime::now())?;
    let read = |(_, path): (SystemTime, PathBuf)| {
        let text = std::fs::read_to_string(&path).ok()?;
        Some(Saved { id: path.file_stem()?.to_str()?.into(), title: title(&text), text })
    };
    Ok(files(&dir)?.into_iter().filter_map(read).collect())
}

fn title(text: &str) -> String {
    let Ok(r) = serde_json::from_str::<Report>(text) else { return "A report that is not complete".into() };
    let number = r.number.unwrap_or_default();
    let what = match r.what {
        What::Panic => format!("Error in Heron at {}", r.place.as_deref().unwrap_or("an unknown place")),
        What::Signal => format!("Heron was stopped by signal {number}"),
        What::ExitCode => format!("Heron ended with exit code {number}"),
    };
    format!("{what}, {}", r.when)
}

/// One report, for the owner to look at, copy, save or send.
pub fn one(home: &Path, id: &str) -> Result<Option<Saved>> {
    Ok(list(home)?.into_iter().find(|r| r.id == id))
}

/// The inbox that Heron's makers read (packaging/crash-inbox). None until it runs: then there is no Send.
const INBOX: Option<&str> = None;

/// Where a report the owner sends goes. `HERON_CRASH_INBOX` names another one, for tests and own builds.
pub fn inbox() -> Option<String> {
    std::env::var("HERON_CRASH_INBOX").ok().filter(|u| !u.is_empty()).or_else(|| INBOX.map(Into::into))
}

/// Send one report, exactly as the owner was shown it. Only a button or a command of the owner's
/// calls this; nothing in Heron may do so by itself.
pub async fn send(inbox: &str, shown: &Saved) -> Result<()> {
    // Someone may have written in the file. Only a report as Heron makes them leaves this computer.
    if serde_json::from_str::<Report>(&shown.text).is_err() {
        bail!("This report was changed or is not complete, so it can't be sent.");
    }
    let url = url::Url::parse(inbox)?.join("/v1/report")?;
    let local = matches!(url.host_str(), Some("127.0.0.1" | "localhost"));
    if url.scheme() != "https" && !local {
        bail!("Crash reports are only sent over https.");
    }
    let client = reqwest::Client::builder().redirect(reqwest::redirect::Policy::none()).timeout(Duration::from_secs(20)).build()?;
    let answer = client.post(url).header("content-type", "application/json").body(shown.text.clone()).send().await.map_err(|_| anyhow::anyhow!("The report could not be sent. Check your internet connection and try again."))?;
    match answer.status().as_u16() {
        200 => Ok(()),
        429 | 503 => bail!("The inbox takes no more reports right now. Try again later."),
        code => bail!("The inbox did not take the report (answer {code}). It is still on this computer."),
    }
}

/// False when there is no such report.
pub fn delete(home: &Path, id: &str) -> Result<bool> {
    // The id is only compared, never made into a path.
    let Some((_, path)) = files(&folder(home))?.into_iter().find(|(_, p)| p.file_stem().is_some_and(|s| s == id)) else { return Ok(false) };
    std::fs::remove_file(path)?;
    Ok(true)
}

/// How many were deleted.
pub fn delete_all(home: &Path) -> Result<usize> {
    let all = files(&folder(home))?;
    for (_, path) in &all {
        std::fs::remove_file(path)?;
    }
    Ok(all.len())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A home with reports turned on.
    fn home() -> tempfile::TempDir {
        let dir = tempfile::tempdir().unwrap();
        set_enabled(dir.path(), true).unwrap();
        dir
    }

    #[test]
    fn crash_reports_are_off_until_turned_on_and_then_record_nothing_when_off_again() {
        let dir = tempfile::tempdir().unwrap();
        assert!(!Config::default().agent.crash_reports);
        assert!(!enabled(dir.path()));
        assert!(!record_exit(dir.path(), What::Signal, 11).unwrap());
        assert!(!dir.path().join("crashes").exists());
        set_enabled(dir.path(), true).unwrap();
        assert!(record_exit(dir.path(), What::Signal, 11).unwrap());
        set_enabled(dir.path(), false).unwrap();
        assert!(!record_exit(dir.path(), What::Signal, 11).unwrap());
        assert_eq!(list(dir.path()).unwrap().len(), 1, "what was there stays until it is deleted");
        std::fs::write(dir.path().join("config.toml"), "not toml [").unwrap();
        assert!(!enabled(dir.path()), "settings that cannot be read are off");
    }

    #[test]
    fn a_crash_exit_is_a_known_number_and_a_panic_is_not_recorded_twice() {
        let dir = home();
        for (what, number) in [(What::Signal, 0), (What::Signal, 65), (What::ExitCode, 0), (What::ExitCode, 256), (What::ExitCode, -1), (What::Panic, 1)] {
            assert!(record_exit(dir.path(), what, number).is_err(), "{what:?} {number}");
        }
        assert!(!record_exit(dir.path(), What::ExitCode, PANIC_EXIT).unwrap());
        assert!(record_exit(dir.path(), What::ExitCode, 1).unwrap());
        let all = list(dir.path()).unwrap();
        assert_eq!(all.len(), 1);
        assert!(all[0].title.starts_with("Heron ended with exit code 1, 20"), "{}", all[0].title);
    }

    #[test]
    fn crash_reports_lose_the_folders_of_the_computer_that_built_heron() {
        for (path, short) in [
            ("src/agent.rs", "src/agent.rs"),
            (r"src\server\chat.rs", "src/server/chat.rs"),
            ("/Users/sam/.cargo/registry/src/index.crates.io-1949cf8c6b5b557f/tokio-1.48.0/src/sync/mutex.rs", "tokio-1.48.0/src/sync/mutex.rs"),
            (r"C:\Users\sam\.cargo\registry\src\index.crates.io-1949\url-2.5.0\src\lib.rs", "url-2.5.0/src/lib.rs"),
            ("/rustc/0123abcd/library/core/src/option.rs", "library/core/src/option.rs"),
            ("/Users/sam/src/secret-project/target/debug/build/x/out/made.rs", "made.rs"),
            ("/home/sam/rustc/notes/x.rs", "x.rs"),
            ("../sam/x.rs", "x.rs"),
            ("src/../../sam/x.rs", "x.rs"),
        ] {
            assert_eq!(source_file(path), short, "{path}");
        }
    }

    #[test]
    fn crash_reports_keep_function_names_only() {
        let trace = "   0: heron::crash_reports::record_panic\n             at ./src/crash_reports.rs:1:2\n   1: core::panicking::panic_fmt\n             at /rustc/abc/library/core/src/panicking.rs:80:14\n   2: heron::agent::run\n             at /Users/sam/heron/src/agent.rs:3:4\n      heron::agent::inlined\n   3: <unknown>\n   4: heron::odd</Users/sam>::f\n   5: std::panicking::catch_unwind\n   6: __libc_start_main\n";
        assert_eq!(functions(trace).unwrap(), ["heron::agent::run", "heron::agent::inlined"]);
        assert!(functions("   0: <unknown>\n   1: __libc_start_main\n   2: _start\n").is_none(), "a stripped build has none");
    }

    #[test]
    fn crash_reports_keep_the_newest_twenty_for_thirty_days() {
        let dir = home();
        let crashes = dir.path().join("crashes");
        std::fs::create_dir(&crashes).unwrap();
        let now = SystemTime::now();
        let put = |name: &str, age: Duration| {
            let path = crashes.join(name);
            std::fs::write(&path, "{}").unwrap();
            std::fs::File::options().write(true).open(&path).unwrap().set_modified(now - age).unwrap();
        };
        put("old.json", KEEP_FOR + Duration::from_secs(60));
        put("nearly.json", KEEP_FOR - Duration::from_secs(60));
        put("notes.txt", KEEP_FOR * 2);
        prune(&crashes, now).unwrap();
        assert!(!crashes.join("old.json").exists());
        assert!(crashes.join("nearly.json").exists());
        assert!(crashes.join("notes.txt").exists(), "a file that is not a report is left alone");
        for i in 1..=25 {
            put(&format!("r{i:02}.json"), Duration::from_secs(i * 60));
        }
        assert!(record_exit(dir.path(), What::Signal, 6).unwrap());
        let ids: Vec<String> = list(dir.path()).unwrap().into_iter().map(|r| r.id).collect();
        assert_eq!(ids.len(), KEEP);
        assert_eq!(ids[1..], (1..KEEP).map(|i| format!("r{i:02}")).collect::<Vec<_>>(), "the newest are kept");
    }

    #[test]
    fn crash_reports_are_deleted_one_by_one_or_all_and_by_no_other_path() {
        let dir = home();
        for number in [6, 11, 9] {
            record_exit(dir.path(), What::Signal, number).unwrap();
        }
        std::fs::write(dir.path().join("keep.json"), "{}").unwrap();
        assert!(!delete(dir.path(), "../keep").unwrap());
        let id = list(dir.path()).unwrap()[0].id.clone();
        assert_eq!(one(dir.path(), &id).unwrap().unwrap().id, id);
        assert!(delete(dir.path(), &id).unwrap());
        assert!(one(dir.path(), &id).unwrap().is_none());
        assert!(!delete(dir.path(), &id).unwrap());
        assert_eq!(delete_all(dir.path()).unwrap(), 2);
        assert_eq!(delete_all(dir.path()).unwrap(), 0);
        assert!(dir.path().join("keep.json").exists());
    }

    /// Answers one request with `status` and gives back what was asked.
    async fn one_answer(status: &'static str) -> (String, tokio::task::JoinHandle<String>) {
        use tokio::io::{AsyncReadExt, AsyncWriteExt};
        let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
        let url = format!("http://{}", listener.local_addr().unwrap());
        let asked = tokio::spawn(async move {
            let (mut socket, _) = listener.accept().await.unwrap();
            let (mut got, mut part) = (Vec::new(), [0; 4096]);
            while !got.ends_with(b"}\n") {
                let n = socket.read(&mut part).await.unwrap();
                assert!(n > 0, "the request ended early");
                got.extend_from_slice(&part[..n]);
            }
            socket.write_all(format!("HTTP/1.1 {status}\r\nlocation: http://127.0.0.1:1/\r\ncontent-length: 0\r\nconnection: close\r\n\r\n").as_bytes()).await.unwrap();
            String::from_utf8(got).unwrap()
        });
        (url, asked)
    }

    #[tokio::test]
    async fn a_sent_crash_report_is_the_text_that_was_shown_and_nothing_else() {
        let dir = home();
        record_exit(dir.path(), What::Signal, 11).unwrap();
        let shown = list(dir.path()).unwrap().remove(0);
        let (url, asked) = one_answer("200 OK").await;
        send(&url, &shown).await.unwrap();
        let asked = asked.await.unwrap();
        let (head, body) = asked.split_once("\r\n\r\n").unwrap();
        assert_eq!(body, shown.text);
        assert!(head.starts_with("POST /v1/report HTTP/1.1"));
        let mut names: Vec<_> = head.lines().skip(1).map(|l| l.split(':').next().unwrap().to_lowercase()).collect();
        names.sort();
        assert_eq!(names, ["accept", "accept-encoding", "content-length", "content-type", "host"], "no header says who sent it");
        for (status, says) in [("429 Too Many Requests", "right now"), ("302 Found", "answer 302"), ("400 Bad Request", "answer 400")] {
            let (url, _asked) = one_answer(status).await;
            assert!(send(&url, &shown).await.unwrap_err().to_string().contains(says), "{status}");
        }
    }

    #[tokio::test]
    async fn a_changed_crash_report_or_an_open_connection_sends_nothing() {
        let dir = home();
        record_exit(dir.path(), What::Signal, 11).unwrap();
        let shown = list(dir.path()).unwrap().remove(0);
        assert!(send("http://example.com", &shown).await.unwrap_err().to_string().contains("https"));
        for text in [shown.text.replacen('{', "{\"note\": \"my key\",", 1), "hello".into()] {
            let changed = Saved { text, id: shown.id.clone(), title: String::new() };
            assert!(send("http://127.0.0.1:1", &changed).await.unwrap_err().to_string().contains("was changed"));
        }
    }

    #[test]
    fn crash_reports_say_how_long_heron_ran_only_roughly() {
        assert_eq!([59, 60, 3600, 86400].map(|s| running_for(Duration::from_secs(s))), ["less than a minute", "less than an hour", "less than a day", "more than a day"]);
        assert_eq!(plain("15.2"), "15.2");
        assert_eq!(plain("<sam@home>"), "unknown");
    }
}

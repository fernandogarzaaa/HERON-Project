//! The panic hook as `main` installs it, for real panics. A hook is one per program, so these checks
//! have a program of their own and share one test.

use heron::crash_reports;
use std::collections::BTreeSet;
use std::path::Path;

/// Every field a report may have. A new one has to be added here and to docs/features/crash-reports.md.
const ALLOWED: &[&str] = &["what", "heron_version", "build", "os", "os_version", "cpu", "when", "running_for", "thread", "place", "message", "functions", "functions_note", "number"];

/// Wait for the task, and the text of the report it left.
async fn newest_after(home: &Path, before: usize, task: tokio::task::JoinHandle<()>) -> String {
    assert!(task.await.unwrap_err().is_panic());
    let all = crash_reports::list(home).unwrap();
    assert_eq!(all.len(), before + 1);
    all.into_iter().next().unwrap().text
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn a_panic_leaves_a_report_without_the_owners_data_and_heron_goes_on() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path().join("home-of-sam");
    std::panic::set_hook(Box::new(crash_reports::record_panic));
    crash_reports::start(&home);

    // Off, as it is at first: nothing is written.
    assert!(tokio::spawn(async { panic!("off") }).await.is_err());
    assert!(!home.join("crashes").exists());

    crash_reports::set_enabled(&home, true).unwrap();
    let secrets = ["sk-or-v1-fake0123456789", "/Users/sam/Documents/taxes.pdf", "please tell my doctor"];
    let said = secrets.join(" ");
    let text = newest_after(&home, 0, tokio::spawn(async move { panic!("could not send {said}") })).await;
    println!("{text}");
    for secret in secrets.iter().chain(&["could not send", "home-of-sam", env!("CARGO_MANIFEST_DIR")]) {
        assert!(!text.contains(secret), "{secret} is in {text}");
    }
    let report: serde_json::Map<String, serde_json::Value> = serde_json::from_str(&text).unwrap();
    assert!(report["message"].as_str().unwrap().starts_with("Left out"));
    assert_eq!(report["what"], "panic");
    assert_eq!(report["place"].as_str().unwrap().split(':').next(), Some("crash_reports.rs"));
    assert!(report["when"].as_str().unwrap().ends_with(":00 UTC"));
    // Tests are built with names, so the function that panicked comes first.
    if report.contains_key("functions") {
        assert!(report["functions"][0].as_str().unwrap().starts_with("crash_reports::a_panic_leaves"), "{text}");
    } else {
        assert!(report["functions_note"].is_string());
    }

    // A message that is fixed in the program is kept, and so is a thread name of the runtime.
    let fixed = newest_after(&home, 1, tokio::spawn(async { panic!("the list was empty") })).await;
    assert!(fixed.contains(r#""message": "the list was empty""#), "{fixed}");
    assert!(fixed.contains(r#""thread": "tokio-r"#), "{fixed}");

    // Another thread's name can come from anywhere. A payload that is no text at all is fine too.
    let odd = std::thread::Builder::new().name("sam's thread".into()).spawn(|| std::panic::panic_any(vec!["sam's words"])).unwrap();
    assert!(odd.join().is_err());
    let odd = crash_reports::list(&home).unwrap().remove(0).text;
    assert!(odd.contains(r#""thread": "other""#) && !odd.contains("sam"), "{odd}");

    // What the Mac app adds has a kind and a number only.
    assert!(crash_reports::record_exit(&home, crash_reports::What::Signal, 11).unwrap());

    let all = crash_reports::list(&home).unwrap();
    assert_eq!(all.len(), 4);
    let allowed: BTreeSet<&str> = ALLOWED.iter().copied().collect();
    let mut seen = BTreeSet::new();
    for saved in &all {
        let report: serde_json::Map<String, serde_json::Value> = serde_json::from_str(&saved.text).unwrap();
        for key in report.keys() {
            assert!(allowed.contains(key.as_str()), "{key} is not on the list");
            seen.insert(key.clone());
        }
    }
    assert!(seen.len() >= ALLOWED.len() - 1, "only `functions_note` may be missing: {seen:?}");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = |p: &Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o777;
        assert_eq!(mode(&home.join("crashes")), 0o700);
        for saved in &all {
            assert_eq!(mode(&home.join("crashes").join(format!("{}.json", saved.id))), 0o600);
        }
    }

    // Turned off in another Heron: this one stops at once, and still runs tasks.
    crash_reports::set_enabled(&home, false).unwrap();
    assert!(tokio::spawn(async { panic!("off again") }).await.is_err());
    assert_eq!(crash_reports::list(&home).unwrap().len(), 4);
    assert_eq!(tokio::spawn(async { 7 }).await.unwrap(), 7);
}

/// The real program, and a real panic in it: `println!` to a full disk. Its message is put together
/// at run time, so it stays out.
#[test]
#[cfg(target_os = "linux")]
fn the_program_records_its_own_panic_and_the_command_shows_and_deletes_it() {
    let dir = tempfile::tempdir().unwrap();
    let heron = |args: &[&str], out: std::process::Stdio| {
        let mut command = std::process::Command::new(env!("CARGO_BIN_EXE_heron"));
        command.arg("crash-reports").args(args).env("HERON_HOME", dir.path()).stdout(out).output().unwrap()
    };
    let said = |args: &[&str]| {
        let out = heron(args, std::process::Stdio::piped());
        assert!(out.status.success(), "{args:?}: {}", String::from_utf8_lossy(&out.stderr));
        String::from_utf8(out.stdout).unwrap()
    };
    let crash = || {
        let full = std::fs::File::options().write(true).open("/dev/full").unwrap();
        assert_eq!(heron(&[], full.into()).status.code(), Some(101), "a panic still ends the command as before");
    };
    crash();
    assert_eq!(said(&["list"]).lines().count(), 1, "off records nothing");
    said(&["on"]);
    crash();
    let list = said(&["list"]);
    let id = list.lines().nth(1).unwrap().split_whitespace().next().unwrap();
    let text = said(&["show", id]);
    println!("{text}");
    assert_eq!(text, std::fs::read_to_string(dir.path().join(format!("crashes/{id}.json"))).unwrap());
    assert!(text.contains(r#""thread": "main""#) && text.contains("Left out") && !text.contains("No space left"), "{text}");
    said(&["off"]);
    crash();
    said(&["delete", id]);
    assert_eq!(said(&["delete", "all"]), "Deleted 0.\n");
    assert!(!heron(&["show", id], std::process::Stdio::piped()).status.success());
}

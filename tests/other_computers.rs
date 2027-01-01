//! Commands on the owner's other computers, through a stand-in `ssh` that runs them here in a
//! session of their own, as an ssh server does.
#![cfg(unix)]

use heron::agent::{null_sink, Session};
use heron::app::App;
use heron::computers;
use heron::config::Config;
use heron::llm::{Message, ScriptedLlm};
use heron::permissions::{AllowAll, DenyAll, Mode, Policy};
use heron::store::Store;
use serde_json::json;
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::sync::{Arc, OnceLock};
use std::time::Duration;

const SSH: &str = r#"#!/usr/bin/perl
use POSIX;
my $here = $0; $here =~ s,/[^/]*$,,;
open(my $log, '>>', "$here/calls"); print $log join(' ', @ARGV), "\n"; close($log);
my $host = $ARGV[-2];
if ($host eq 'me@new') { print STDERR "Host key verification failed.\n"; exit 255; }
POSIX::setsid();
exec('/bin/sh', '-c', $ARGV[-1]);
"#;

/// The folder with the stand-in, which is first on the PATH of this whole test program.
fn stand_in() -> &'static Path {
    static AT: OnceLock<PathBuf> = OnceLock::new();
    AT.get_or_init(|| {
        let at = tempfile::tempdir().unwrap().keep();
        std::fs::write(at.join("ssh"), SSH).unwrap();
        std::fs::set_permissions(at.join("ssh"), std::fs::Permissions::from_mode(0o755)).unwrap();
        std::env::set_var("PATH", format!("{}:{}", at.display(), std::env::var("PATH").unwrap()));
        at
    })
}

struct Bench {
    app: App,
    llm: Arc<ScriptedLlm>,
    /// The folder on the other computer.
    there: PathBuf,
    _dir: tempfile::TempDir,
}

async fn bench(calls: Vec<serde_json::Value>) -> Bench {
    stand_in();
    let dir = tempfile::tempdir().unwrap();
    let there = dunce::canonicalize(dir.path()).unwrap().join("it's there");
    std::fs::create_dir_all(&there).unwrap();
    let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
    cfg.agent.auto_memory = false;
    cfg.agent.ambient_context = false;
    cfg.ensure_home().unwrap();
    let mut script: Vec<Message> = calls.into_iter().map(|c| ScriptedLlm::tool_call("other_computer", c)).collect();
    script.push(Message::assistant("done"));
    let llm = Arc::new(ScriptedLlm::new(script));
    let app = App::assemble(cfg, dir.path().join("ws"), Store::in_memory().unwrap(), llm.clone()).await.unwrap();
    heron::risk_notice::accept_current(&app.store).unwrap();
    Bench { app, llm, there, _dir: dir }
}

impl Bench {
    async fn add(&self) {
        computers::add(&self.app.store, "mini", "me@mini:2222", self.there.to_str().unwrap()).await.unwrap();
    }

    /// One turn, and what each call gave back.
    async fn turn(&self, yes: bool) -> Vec<String> {
        let mut agent = if yes { self.app.agent(Arc::new(AllowAll)) } else { self.app.agent(Arc::new(DenyAll)) };
        agent.policy = Arc::new(Policy::new(Mode::Auto, &[], &[]));
        let mut session = Session::create(&self.app.store, "t").unwrap();
        agent.run_turn(&mut session, "go", &null_sink()).await.unwrap();
        session.messages.iter().filter(|m| m.role == "tool").map(|m| m.text().to_string()).collect()
    }

    fn offered(&self) -> Option<String> {
        let requests = self.llm.requests.lock().unwrap();
        requests[0].tools.iter().find(|t| t["function"]["name"] == "other_computer").map(|t| t["function"]["description"].as_str().unwrap().to_string())
    }
}

#[tokio::test]
async fn a_command_runs_there_with_its_input_and_its_exit_code() {
    let on = |command: &str| json!({"computer": "mini", "command": command});
    let b = bench(vec![
        json!({"computer": "mini", "command": "cat > 'a file.txt'", "input": "it's\n$HOME `x`\n"}),
        on("pwd; cat 'a file.txt'; echo \"$((1+1))\" 'it'\\''s'"),
        on("echo oops >&2; exit 3"),
        on("echo \"unfinished"),
    ])
    .await;
    b.add().await;
    let got = b.turn(true).await;
    assert_eq!(std::fs::read_to_string(b.there.join("a file.txt")).unwrap(), "it's\n$HOME `x`\n");
    assert!(got[1].contains("source=\"other_computer\">\n[on mini]") && got[1].contains(&format!("{}\nit's\n$HOME `x`\n2 it's", b.there.display())), "{}", got[1]);
    assert!(got[2].contains("oops") && got[2].contains('3'), "{}", got[2]);
    assert!(got[3].contains("[on mini]"), "{}", got[3]);
    let calls = std::fs::read_to_string(stand_in().join("calls")).unwrap();
    let call = calls.lines().find(|l| l.contains("me@mini")).unwrap();
    assert!(call.ends_with("-p 2222 -- me@mini exec sh") && call.contains("ForwardAgent=no") && call.contains("BatchMode=yes"), "{call}");
    assert!(b.offered().unwrap().contains("Computers: mini (starts in"));
}

/// About one command in ten did not start on a busy Mac.
#[tokio::test]
async fn every_command_starts_when_many_run_side_by_side() {
    let b = bench(vec![]).await;
    for _ in 0..8 {
        let adding = (0..8).map(|n| computers::add(&b.app.store, ["a", "b", "c", "d", "e", "f", "g", "h"][n], "me@busy", b.there.to_str().unwrap()));
        for added in futures_util::future::join_all(adding).await {
            added.unwrap();
        }
        for name in ["a", "b", "c", "d", "e", "f", "g", "h"] {
            computers::remove(&b.app.store, name).unwrap();
        }
    }
}

#[tokio::test]
async fn it_asks_even_to_look_and_does_nothing_without_a_yes() {
    let b = bench(vec![json!({"computer": "mini", "command": "touch made"})]).await;
    b.add().await;
    let got = b.turn(false).await;
    assert!(got[0].contains("Permission denied"), "{}", got[0]);
    assert!(!b.there.join("made").exists());
}

#[tokio::test]
async fn only_an_added_computer_is_reached_and_a_name_never_changes_hands() {
    let b = bench(vec![json!({"computer": "mini", "command": "touch made"})]).await;
    let got = b.turn(true).await;
    assert!(got[0].contains("No other computer was added"), "{}", got[0]);
    assert_eq!(b.offered(), None, "the tool is not offered before one is added");
    let store = &b.app.store;
    b.add().await;
    assert!(computers::add(store, "mini", "me@else", "").await.unwrap_err().to_string().contains("is already me@mini:2222"));
    computers::remove(store, "mini").unwrap();
    assert!(computers::all(store).unwrap().is_empty() && computers::get(store, "mini").is_err());
    assert!(computers::add(store, "mini", "me@else", "").await.unwrap_err().to_string().contains("was the name of me@mini:2222"));
    b.add().await;
    assert_eq!(computers::all(store).unwrap().len(), 1);
    // One whose key the owner has not checked, and a folder that is not there.
    let why = computers::add(store, "new", "me@new", "").await.unwrap_err().to_string();
    assert!(why.contains("ssh me@new") && why.contains("compare the key"), "{why}");
    assert!(computers::add(store, "nas", "me@nas", "/not/there").await.is_err());
    assert_eq!(computers::all(store).unwrap().len(), 1);
}

fn runs_there(b: &Bench, file: &str) -> Option<String> {
    let pid = std::fs::read_to_string(b.there.join(file)).unwrap();
    // One that has ended and was not collected yet shows as Z.
    let state = std::process::Command::new("ps").args(["-o", "stat=", "-p", pid.trim()]).output().unwrap().stdout;
    let state = String::from_utf8_lossy(&state).trim().to_string();
    (!state.is_empty() && !state.starts_with('Z')).then_some(state)
}

/// Ends within `limit`, or says what still runs. A busy machine needs a moment.
async fn ends_there(b: &Bench, limit: Duration) {
    let until = std::time::Instant::now() + limit;
    for file in ["pid", "pid2"] {
        while let Some(state) = runs_there(b, file) {
            assert!(std::time::Instant::now() < until, "{file} still runs there: {state}");
            tokio::time::sleep(Duration::from_millis(50)).await;
        }
    }
}

const TOO_LONG: &str = "echo $$ > pid; sleep 60 & echo $! > pid2; wait";

#[tokio::test]
async fn a_command_that_takes_too_long_ends_there_too() {
    let b = bench(vec![json!({"computer": "mini", "command": TOO_LONG, "timeout_secs": 2})]).await;
    b.add().await;
    let got = b.turn(true).await;
    assert!(got[0].contains("still running after 2s"), "{}", got[0]);
    ends_there(&b, Duration::from_secs(5)).await;
}

/// Now and then one kept running on a Mac after it was cut off.
#[tokio::test]
async fn every_command_cut_off_ends_there_when_many_run_side_by_side() {
    let one = || async {
        let b = bench(vec![json!({"computer": "mini", "command": TOO_LONG, "timeout_secs": 5})]).await;
        b.add().await;
        let got = b.turn(true).await;
        assert!(got[0].contains("still running after 5s"), "{}", got[0]);
        ends_there(&b, Duration::from_secs(10)).await;
    };
    futures_util::future::join_all((0..48).map(|_| one())).await;
}

//! Heron command-line interface: interactive chat, one-shot runs, the local web UI,
//! the scheduler daemon, and management commands.

use anyhow::{bail, Context, Result};
use async_trait::async_trait;
use clap::{Parser, Subcommand};
use heron::agent::{Agent, Event, EventSink, Session};
use heron::app::App;
use heron::channel_pair::{self, Surface};
use heron::config::Config;
use heron::handover;
use heron::permissions::{Approval, ApprovalRequest, Approver, DenyAll, Mode};
use heron::util::fmt_ts;
use std::io::{IsTerminal, Read, Write};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use zeroize::Zeroizing;

/// Counts only in the process that reads a document.
#[global_allocator]
static MEMORY: heron::memory_cap::Capped = heron::memory_cap::Capped::new();

#[derive(Parser)]
#[command(name = "heron", version, about = "Heron — a local-first personal AI agent", long_about = None)]
struct Cli {
    /// Folder to work in (default: current directory)
    #[arg(short = 'C', long, global = true)]
    workspace: Option<PathBuf>,
    /// Permission mode: readonly | ask | auto | yolo
    #[arg(long, global = true)]
    mode: Option<String>,
    /// Model to use for this run
    #[arg(long, global = true)]
    model: Option<String>,
    #[command(subcommand)]
    command: Option<Cmd>,
}

#[derive(Subcommand)]
enum Cmd {
    /// Interactive chat in the terminal (default)
    Chat {
        /// Continue the most recent conversation
        #[arg(short = 'c', long = "continue", conflicts_with = "session")]
        cont: bool,
        /// Resume a conversation by id (or unique prefix)
        #[arg(short, long)]
        session: Option<String>,
    },
    /// Run a single request and print the answer (reads stdin if piped)
    Run {
        prompt: Vec<String>,
        #[arg(short, long)]
        session: Option<String>,
        /// Work in a new copy of this git project, so the project itself does not change
        #[arg(long, conflicts_with = "session")]
        copy: bool,
        /// Start the copy from this branch, here or on the project's remote
        #[arg(long, requires = "copy", value_name = "BRANCH")]
        from: Option<String>,
    },
    /// Copies of a project that conversations work in: see, save, bring in, publish, throw away
    Copy {
        #[command(subcommand)]
        action: Option<CopyCmd>,
    },
    /// Your other computers, where Heron can run commands over your own ssh
    Computer {
        #[command(subcommand)]
        action: Option<ComputerCmd>,
    },
    /// Your iPhones: pair one with a code, list them, remove one
    Phone {
        #[command(subcommand)]
        action: Option<PhoneCmd>,
    },
    /// Start the app in your browser, with the scheduler running
    Serve {
        #[arg(long)]
        port: Option<u16>,
        /// Do not open the browser automatically
        #[arg(long)]
        no_open: bool,
        /// For the Mac app: bind 127.0.0.1 on a free port, print one JSON line with the port and
        /// token, and exit when stdin closes
        #[arg(long)]
        print_endpoint: bool,
        /// For a Heron that stays on, on a Linux server: this computer only, a link that survives a
        /// restart, and no start without a sandbox and an encrypted vault. See `heron link`
        #[arg(long, conflicts_with = "print_endpoint")]
        server: bool,
    },
    /// Print the private link to a Heron started with `heron serve --server`
    Link,
    /// Run only the scheduler (reminders and recurring jobs)
    Daemon,
    /// Create a starter config file
    Init,
    /// Check configuration and connectivity
    Doctor {
        /// After a rebuild that may have lost "never" rules, once you have checked them in Heron's
        /// settings: let go of the damaged value kept for recovery (`deny_rules_damaged`)
        #[arg(long)]
        clear_damaged_nevers: bool,
    },
    /// List model providers (HTTP and subscription CLIs) with install and login status
    Providers,
    /// Measure memory retrieval quality with the built-in test set
    Eval {
        /// Use the local neural model (needs a build with the `neural` feature; downloads it on first use)
        #[arg(long, conflicts_with_all = ["spec", "diff", "calibrate"])]
        neural: bool,
        /// Score a structured eval spec (JSON) from recorded outputs. No model is called.
        #[arg(long, value_name = "FILE", conflicts_with_all = ["diff", "calibrate"])]
        spec: Option<std::path::PathBuf>,
        /// Compare two eval summaries or stored run JSON files: baseline then candidate
        #[arg(long, num_args = 2, value_names = ["BASELINE", "CANDIDATE"], conflicts_with = "calibrate")]
        diff: Option<Vec<std::path::PathBuf>>,
        /// Judge calibration JSON: labelled items with human and judge verdicts
        #[arg(long, value_name = "FILE")]
        calibrate: Option<std::path::PathBuf>,
    },
    /// List recent conversations
    Sessions,
    /// Manage long-term memory
    Memory {
        #[command(subcommand)]
        action: Option<MemoryCmd>,
    },
    /// List tasks
    Tasks,
    /// List reminders and scheduled jobs
    Schedules,
    /// Show what each step of a saved automation would do, without doing it
    DryRun {
        /// The automation's number, from `heron schedules`
        id: i64,
    },
    /// Show results delivered by scheduled jobs
    Inbox {
        /// Show the messages before this one. The command prints the number when there are older ones.
        #[arg(long, value_name = "ID")]
        before: Option<i64>,
    },
    /// Heron runs this itself: one document on stdin, its text on stdout
    #[command(name = "read-document", hide = true)]
    ReadDocument { kind: String },
    /// Show the audit log of tool actions
    Audit,
    /// Watch how permission answers agree with a later standing class. This version only reports.
    StagedTrust {
        #[command(subcommand)]
        action: Option<StagedTrustCmd>,
    },
    /// Look up a package in its public registry before installing it
    Slopguard {
        /// Package name, with an optional version (name@1.2.3 or name==1.2.3)
        name: String,
        /// npm, pypi or crates
        #[arg(long, default_value = "npm")]
        registry: String,
    },
    /// Show recent runs and the changes each one made
    Runs,
    /// Save a meeting transcript and read it back
    Meeting {
        #[command(subcommand)]
        action: MeetingCmd,
    },
    /// Pair Slack, Discord or Teams with this computer
    Channel {
        #[command(subcommand)]
        action: ChannelCmd,
    },
    /// Heron as a bot in Slack, Discord, Teams or email: connect, pair, allow, limits, on and off
    Bot {
        #[command(subcommand)]
        action: BotCmd,
    },
    /// Keep the scheduler running after you quit (macOS login item)
    Service {
        #[command(subcommand)]
        action: ServiceCmd,
    },
    /// Show recent outbound network destinations
    Egress,
    /// Show what Heron changed in the last 30 days, and take changes back
    Changes {
        /// Take back the change with this number (repeat for more)
        #[arg(long, value_name = "NUMBER")]
        undo: Vec<i64>,
        /// Show only what can be taken back now
        #[arg(long)]
        undoable: bool,
    },
    /// Put back the files one run wrote or edited
    UndoRun {
        /// The run's id
        run_id: String,
        /// Restore the one conflicting file anyway, quoting the confirmation the last attempt printed
        #[arg(long)]
        restore_anyway: Option<String>,
    },
    /// Find unfinished sessions in your other AI tools (Codex, Claude Code)
    Inherit {
        #[command(subcommand)]
        action: Option<InheritCmd>,
    },
    /// Reports of Heron's own crashes: off until you turn them on, kept on this computer, sent only when you send one
    CrashReports {
        #[command(subcommand)]
        action: Option<CrashReportsCmd>,
    },
    /// Show how many tokens have been used, what is left and where the month is heading
    Usage,
    /// Serve Heron's memory and tasks to other apps over MCP (stdio)
    McpServe,
    /// Save a complete copy of Heron's data (conversations, memory, reminders, automations, activity log)
    Backup {
        /// Where to write the copy (default: the `backups` folder inside Heron's home). Must not exist yet.
        #[arg(long)]
        to: Option<PathBuf>,
        /// Make one encrypted .heronbackup file to move to another computer. It asks for a password (or
        /// reads HERON_BACKUP_PASSWORD), and nobody can open the file without it.
        #[arg(long = "move")]
        move_: bool,
    },
    /// Replace Heron's data with a saved copy. Close Heron first. What is there now is saved before it is replaced.
    Restore {
        /// The copy to restore (one made by `heron backup`, with or without --move, or one Heron made before an upgrade)
        file: PathBuf,
    },
}

#[derive(Subcommand)]
enum StagedTrustCmd {
    /// Show proposed and sealed classes
    Classes,
    /// Seal a proposed class. Nothing is sealed unless you do this.
    Seal {
        /// The class id from `heron staged-trust classes`
        class_id: String,
    },
    /// Agreement between your answers and the shadow note
    Report {
        /// How many days to include (default 14)
        #[arg(long, default_value_t = 14)]
        days: u32,
    },
}

#[derive(Subcommand)]
enum InheritCmd {
    /// List the unfinished sessions (the default)
    List {
        /// Include finished and running sessions
        #[arg(long)]
        all: bool,
    },
    /// Show which AI tools are on this computer; opens no session
    Tools,
    /// Let Heron read the sessions those tools keep
    On,
    /// Stop reading them
    Off,
    /// At a usage limit, go on with another account at once (auto) or ask first (ask)
    OnLimit { choice: LimitChoice },
}

#[derive(Subcommand)]
enum CrashReportsCmd {
    /// List them (default)
    List,
    /// Print one, exactly as it is
    Show { id: String },
    /// Print one, and after your yes send it to Heron's makers
    Send { id: String },
    /// Keep a report when Heron crashes
    On,
    /// Keep no new ones
    Off,
    /// Delete one, or all of them
    Delete {
        /// A report's id, or "all"
        id: String,
    },
}

#[derive(Clone, Copy, clap::ValueEnum)]
enum LimitChoice {
    Auto,
    Ask,
}

#[derive(Subcommand)]
enum ComputerCmd {
    /// List them (default)
    List,
    /// Add one that you can already reach with ssh and a key
    Add {
        /// What you and Heron call it
        name: String,
        /// user@host, user@host:port, or a name from your ssh configuration
        address: String,
        /// The folder there that commands start in, such as '~/shop'
        #[arg(long, default_value = "")]
        folder: String,
    },
    /// Take one away
    Remove { name: String },
}

#[derive(Subcommand)]
enum PhoneCmd {
    /// List them (default)
    List,
    /// Show a code to scan with Heron on the iPhone. Heron must be running
    Pair,
    /// Remove a phone, so it can no longer reach Heron
    Remove {
        /// Its name, or the id `heron phone list` shows
        phone: String,
    },
}

#[derive(Subcommand)]
enum CopyCmd {
    /// List the copies (default)
    List,
    /// Show what a conversation changed in its copy
    Show {
        /// The conversation's id (or unique prefix)
        id: String,
        /// Also print the changed lines
        #[arg(long)]
        patch: bool,
    },
    /// Save the changes as a commit on the copy's branch
    Save {
        id: String,
        /// What changed, in a few words
        #[arg(short, long)]
        message: String,
    },
    /// Bring the project's newer commits into the copy
    Update { id: String },
    /// Bring the copy's changes into the project
    BringIn {
        id: String,
        /// What changed, for changes not saved yet
        #[arg(short, long)]
        message: Option<String>,
        /// Do not ask first
        #[arg(short, long)]
        yes: bool,
    },
    /// Push the copy's branch and open a pull request with `gh`
    Publish {
        id: String,
        /// The pull request's title (default: the conversation's title)
        #[arg(short, long)]
        title: Option<String>,
    },
    /// Let Heron look after the copy's pull request: it fixes failing checks and review comments
    ///
    /// Heron does this while its app or `heron serve` is open. Without --push you look at each fix
    /// first. Run it again after you had a look, to let Heron go on.
    LookAfter {
        id: String,
        /// Send fixes without asking first
        #[arg(long)]
        push: bool,
        /// Merge it once every check has passed and nothing is open: merge, squash or rebase
        #[arg(long, value_name = "HOW", value_parser = merge_method)]
        merge: Option<heron::pull_request::Method>,
        /// Stop looking after it
        #[arg(long, conflicts_with_all = ["push", "merge"])]
        off: bool,
    },
    /// Throw the copy away
    Discard {
        id: String,
        /// Even when the project does not have its changes
        #[arg(short, long)]
        yes: bool,
    },
}

#[derive(Subcommand)]
enum MeetingCmd {
    /// Save a transcript the owner already has
    Save {
        /// A short title
        title: String,
        /// The transcript file
        file: PathBuf,
    },
    /// List saved meetings
    List,
    /// Show one saved meeting
    Show {
        /// The meeting id
        id: String,
    },
}

#[derive(Subcommand)]
enum ChannelCmd {
    /// Show a pairing code
    Pair {
        /// slack, discord or teams
        surface: String,
    },
    /// Which of those chats is paired
    Status,
}

#[derive(Subcommand)]
enum BotCmd {
    /// Each platform: connected, on or off, owner, and how many people and rooms are allowed
    Status,
    /// Save a platform's tokens (read from standard input) and settings. Asks for any setting the
    /// platform cannot start without (Teams: app id and tenant id) unless you give it with --set key=value
    Connect {
        /// slack, discord, teams or email
        surface: String,
        #[arg(long = "set")]
        set: Vec<String>,
    },
    /// Change one setting
    Set { surface: String, key: String, value: String },
    /// Forget a platform's tokens and owner, and turn it off
    Disconnect { surface: String },
    /// Show a code to send Heron from a direct message, to pair yourself as the owner
    Pair { surface: String },
    /// Forget the paired owner
    Unpair { surface: String },
    /// Let Heron answer a person or a room (anyone who mentions Heron there)
    Allow {
        surface: String,
        /// person or room
        who: String,
        id: String,
    },
    /// Stop answering a person or a room
    Disallow { surface: String, who: String, id: String },
    /// Turn a platform on, or with no platform lift the all-off switch
    On { surface: Option<String> },
    /// Turn a platform off, or with no platform every bot at once
    Off { surface: Option<String> },
    /// Show or change the rate limits and budget
    Limits {
        surface: String,
        #[arg(long)]
        sender_gap_secs: Option<i64>,
        #[arg(long)]
        per_sender_hour: Option<u32>,
        #[arg(long)]
        per_room_hour: Option<u32>,
        #[arg(long)]
        per_day: Option<u32>,
        #[arg(long)]
        concurrent: Option<usize>,
        #[arg(long)]
        turn_tokens: Option<u64>,
    },
}

#[derive(Subcommand)]
enum ServiceCmd {
    /// Install the login item and start it
    Install,
    /// Stop the login item and remove it
    Uninstall,
    /// Say whether the login item is installed
    Status,
}

#[derive(Subcommand)]
enum MemoryCmd {
    List,
    Search { query: Vec<String> },
    Add { content: Vec<String> },
    Forget { id: i64 },
}

struct Style {
    on: bool,
}

impl Style {
    fn paint(&self, code: &str, s: &str) -> String {
        if self.on { format!("\x1b[{code}m{s}\x1b[0m") } else { s.to_string() }
    }
    fn dim(&self, s: &str) -> String {
        self.paint("2", s)
    }
    fn bold(&self, s: &str) -> String {
        self.paint("1", s)
    }
    fn red(&self, s: &str) -> String {
        self.paint("31", s)
    }
    fn yellow(&self, s: &str) -> String {
        self.paint("33", s)
    }
    fn blue(&self, s: &str) -> String {
        self.paint("34", s)
    }
}

fn style() -> Style {
    Style { on: std::io::stdout().is_terminal() && std::env::var_os("NO_COLOR").is_none() }
}

/// Asks on the terminal before risky actions.
struct TerminalApprover {
    /// The agent that asks, when it was handed the work.
    who: Option<String>,
}

#[async_trait]
impl Approver for TerminalApprover {
    fn live(&self) -> bool {
        std::io::stdin().is_terminal()
    }
    fn for_bot(&self, name: &str) -> Option<Arc<dyn Approver>> {
        Some(Arc::new(TerminalApprover { who: Some(name.into()) }))
    }
    fn approval_surface(&self) -> Option<&'static str> {
        Some("desktop")
    }
    async fn approve(&self, req: &ApprovalRequest) -> Approval {
        if !std::io::stdin().is_terminal() {
            // Say the real reason, so the model passes on advice that will actually work.
            return Approval::Deny(Some(if req.tainted {
                "this conversation now contains content from outside (a web page, an email or a connected app), so changes need the user's own approval, and nobody is at the keyboard to give it. This is the same in every mode. Tell the user what you would have done and that they can approve it by asking again in `heron chat` or the Heron app".into()
            } else if req.risk.high() {
                "this is a risky action that always needs the user's own approval, and nobody is at the keyboard to give it. Tell the user they can approve it by asking again in `heron chat` or the Heron app".into()
            } else {
                "not running interactively, so nobody can approve this. Re-run with --mode auto to allow file edits and commands".into()
            }));
        }
        let st = style();
        let req = req.clone();
        let who = self.who.clone().unwrap_or_else(|| "Heron".into());
        tokio::task::spawn_blocking(move || {
            let head = if req.risk.high() { st.red(&format!("{who} wants to do something risky")) } else { st.yellow(&format!("{who} wants permission")) };
            eprintln!("\n{head} — {} [{}]", st.bold(&req.tool), req.risk.label());
            if req.tainted {
                eprintln!("  {}", st.yellow("Content from outside (a web page, email or connected app) is in this conversation and may have influenced this request."));
            }
            for line in req.detail.lines() {
                eprintln!("  {line}");
            }
            let lines = req.detail.lines().count();
            if lines > 30 {
                eprintln!("  {}", st.yellow(&format!("That was {} in {lines} lines. Scroll up to read all of it before you answer.", req.tool)));
            }
            let can_always = req.can_always();
            if let Some(text) = req.always_text() {
                eprintln!("  Always: {}", if req.always_serious() { st.yellow(&text) } else { text });
            }
            let on_site = req.always_site_text();
            if let Some(text) = &on_site {
                eprintln!("  Always on this site: {}", st.yellow(text));
            }
            let question = match (can_always, on_site.is_some()) {
                (true, true) => "Allow? [y]es / always on this [s]ite / [a]lways on any site / [n]o: ",
                (true, false) => "Allow? [y]es / [a]lways / [n]o: ",
                _ => "Allow? [y]es / [n]o: ",
            };
            loop {
                eprint!("{question}");
                let _ = std::io::stderr().flush();
                let mut line = String::new();
                if std::io::stdin().read_line(&mut line).unwrap_or(0) == 0 {
                    return Approval::Deny(None);
                }
                match line.trim().to_lowercase().as_str() {
                    "y" | "yes" => return Approval::Once,
                    "a" | "always" if can_always => return Approval::Always,
                    "s" | "site" if on_site.is_some() => return Approval::AlwaysOnSite,
                    "n" | "no" | "" => return Approval::Deny(None),
                    other if other.len() > 3 => return Approval::Deny(Some(format!("the user declined and said: {other}"))),
                    _ => continue,
                }
            }
        })
        .await
        .unwrap_or(Approval::Deny(None))
    }
}

fn terminal_sink() -> EventSink {
    let st = style();
    let mid_line = Arc::new(AtomicBool::new(false));
    Arc::new(move |e| {
        let mut out = std::io::stdout().lock();
        let newline_if_needed = |out: &mut std::io::StdoutLock| {
            if mid_line.swap(false, Ordering::SeqCst) {
                let _ = writeln!(out);
            }
        };
        match e {
            Event::Text(t) => {
                let _ = write!(out, "{t}");
                mid_line.store(!t.ends_with('\n'), Ordering::SeqCst);
            }
            Event::ToolStart { name, summary, .. } => {
                newline_if_needed(&mut out);
                let _ = writeln!(out, "{}", st.dim(&format!("  ▸ {name} {summary}")));
            }
            Event::ToolEnd { ok, preview, name, .. } => {
                newline_if_needed(&mut out);
                if !ok {
                    let _ = writeln!(out, "{}", st.red(&format!("  ✗ {name}: {preview}")));
                }
            }
            Event::Notice(n) | Event::Allowed { text: n, .. } => {
                newline_if_needed(&mut out);
                let _ = writeln!(out, "{}", st.dim(&format!("  {n}")));
            }
            Event::Usage(_) | Event::MessageTaken { .. } | Event::Card(_) => {}
            Event::Model { name, why } => {
                let _ = writeln!(out, "{}", st.dim(&format!("  model: {name} ({why})")));
            }
        }
        let _ = out.flush();
    })
}

/// Resolves when a read from stdin returns 0 bytes. A plain thread, because a blocking read on
/// tokio's stdin can hold up the runtime's shutdown.
async fn stdin_closed() {
    let (tx, rx) = tokio::sync::oneshot::channel::<()>();
    std::thread::spawn(move || {
        let mut stdin = std::io::stdin();
        let mut buf = [0u8; 1024];
        loop {
            match stdin.read(&mut buf) {
                Ok(0) => break,
                Ok(_) => continue,
                Err(e) if e.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => break,
            }
        }
        let _ = tx.send(());
    });
    let _ = rx.await;
}

/// The status `heron`, `heron chat` and `heron run` exit with when the risk notice is not accepted
/// and nobody is at a terminal to accept it.
const RISK_NOTICE_EXIT: i32 = 3;

/// Before the first turn: on a terminal, show the risk notice and ask; otherwise say where to accept
/// it and exit with status 3.
fn ensure_risk_notice(app: &App) -> Result<()> {
    if !heron::risk_notice::blocks(&app.store) {
        return Ok(());
    }
    if !std::io::stdin().is_terminal() {
        eprintln!("Accept Heron's risk notice in the Mac app or by running `heron` in a terminal");
        std::process::exit(RISK_NOTICE_EXIT);
    }
    println!("{}", heron::risk_notice::TEXT);
    print!("Accept these risks? [y/N] ");
    std::io::stdout().flush()?;
    let mut line = String::new();
    std::io::stdin().read_line(&mut line)?;
    if matches!(line.trim().to_lowercase().as_str(), "y" | "yes") {
        heron::risk_notice::accept_current(&app.store)?;
        return Ok(());
    }
    eprintln!("Heron does not run until its risk notice is accepted.");
    std::process::exit(RISK_NOTICE_EXIT);
}

fn print_changes(changes: &heron::project_copy::Changes) {
    if changes.files.is_empty() {
        println!("No changes.");
    }
    for f in &changes.files {
        let lines = match (f.added, f.removed) {
            (Some(a), Some(r)) => format!("+{a} -{r}"),
            _ => "not text".into(),
        };
        println!("  {:<8} {}  {lines}", f.status, f.path);
    }
    if !changes.skipped.is_empty() {
        println!("Left out, because they are git projects of their own: {}", changes.skipped.join(", "));
    }
    if changes.behind > 0 {
        println!("The project has {} newer commit(s). `heron copy update` brings them into the copy.", changes.behind);
    }
}

fn project_copies(app: &App, action: CopyCmd) -> Result<()> {
    use heron::project_copy as pc;
    let store = &app.store;
    match action {
        CopyCmd::List => {
            let open: Vec<_> = pc::all(store)?.into_iter().filter(|c| c.state == pc::State::Open).collect();
            if open.is_empty() {
                println!("No copies. `heron run --copy \"...\"` in a git project starts one.");
            }
            for c in open {
                let what = match pc::changes(store, &c.session_id) {
                    Ok(ch) if ch.files.is_empty() => "nothing the project lacks".to_string(),
                    Ok(ch) => format!("{} file(s) changed{}", ch.files.len(), if ch.unsaved { ", not saved" } else { "" }),
                    Err(e) => format!("{e:#}"),
                };
                println!("{}  {}\n    {} · {what}", &c.session_id[..8], store.session_title(&c.session_id), c.path.display());
                if let Some(w) = heron::pull_request::of(store, &c.session_id)? {
                    println!("    {}{}{}", w.url, if w.on && !w.ended() { " · looked after" } else { "" }, if w.note.is_empty() { String::new() } else { format!("\n    {}", w.note) });
                }
            }
        }
        CopyCmd::Show { id, patch } => {
            let changes = pc::changes(store, &store.resolve_session(&id)?)?;
            print_changes(&changes);
            if patch {
                println!("\n{}", changes.patch);
                if changes.patch_cut {
                    println!("(cut: the rest is too long to show)");
                }
            }
        }
        CopyCmd::Save { id, message } => {
            let id = store.resolve_session(&id)?;
            let seen = pc::changes(store, &id)?;
            match pc::commit(store, &id, &seen.tree, &message)? {
                Some(commit) => println!("Saved as {}.", &commit[..10]),
                None => println!("Nothing new to save."),
            }
        }
        CopyCmd::Update { id } => {
            let id = store.resolve_session(&id)?;
            let conflicts = pc::update(store, &id)?;
            if conflicts.is_empty() {
                println!("The copy has the project's latest commits.");
            } else {
                println!("These files changed in both and now carry conflict marks: {}\nAsk Heron to settle them: heron run --session {} \"settle the conflicts\"", conflicts.join(", "), &id[..8]);
            }
        }
        CopyCmd::BringIn { id, message, yes } => {
            let id = store.resolve_session(&id)?;
            let seen = pc::changes(store, &id)?;
            print_changes(&seen);
            if !yes && !seen.files.is_empty() && !confirm("Bring these into the project?")? {
                return Ok(());
            }
            let into = pc::merge(store, &id, &seen.tree, &message.unwrap_or_else(|| title_or(app, &id)))?;
            println!("Done. The changes are on '{into}' in the project.");
        }
        CopyCmd::Publish { id, title } => {
            let id = store.resolve_session(&id)?;
            let seen = pc::changes(store, &id)?;
            let done = pc::publish(store, &id, &seen.tree, &title.unwrap_or_else(|| title_or(app, &id)), "")?;
            println!("Published {}.", done.branch);
            for line in done.url.iter().chain(&done.note) {
                println!("{line}");
            }
        }
        CopyCmd::LookAfter { id, push, merge, off } => {
            let w = heron::pull_request::look_after(store, &store.resolve_session(&id)?, !off, push, merge)?;
            if off {
                println!("Heron leaves {} alone now.", w.url);
            } else {
                println!("Heron looks after {}.", w.url);
                println!("{}", if push { "It sends fixes on its own." } else { "It asks you to look at each fix first." });
                println!("{}", if merge.is_some() { "It merges once every check has passed and nothing is open." } else { "It does not merge." });
            }
        }
        CopyCmd::Discard { id, yes } => {
            if let Some(kept) = pc::discard(store, &store.resolve_session(&id)?, yes)? {
                println!("Thrown away. To get it back: git branch recovered {}", &kept[..10]);
            } else {
                println!("Thrown away.");
            }
        }
    }
    Ok(())
}

async fn computers(app: &App, action: ComputerCmd) -> Result<()> {
    use heron::computers as pc;
    match action {
        ComputerCmd::List => {
            let all = pc::all(&app.store)?;
            if all.is_empty() {
                println!("No other computers. `heron computer add mini me@mini.local --folder ~/shop` adds one.");
            }
            for c in all {
                println!("{}  {}  {}", c.name, c.address, if c.folder.is_empty() { "~" } else { &c.folder });
            }
        }
        ComputerCmd::Add { name, address, folder } => {
            let said = pc::add(&app.store, &name, &address, &folder).await?;
            println!("Added {name}. It answered: {}", said.replace('\n', ", "));
        }
        ComputerCmd::Remove { name } => {
            pc::remove(&app.store, &name)?;
            println!("Removed {name}. Heron no longer runs commands there.");
        }
    }
    Ok(())
}

async fn phones(app: &App, action: PhoneCmd) -> Result<()> {
    use heron::phones as ph;
    match action {
        PhoneCmd::List => {
            let all = ph::list(&app.store)?;
            if all.is_empty() {
                println!("No phones. `heron phone pair` shows a code to scan.");
            }
            for p in all {
                println!("{}  {}", &p.id[..8], p.name);
            }
        }
        PhoneCmd::Pair => pair_phone(app).await?,
        PhoneCmd::Remove { phone } => {
            let all = ph::list(&app.store)?;
            let found: Vec<_> = all.iter().filter(|p| p.name == phone || (phone.len() >= 4 && p.id.starts_with(&phone))).collect();
            let [one] = found[..] else {
                bail!("{} phones are called \"{phone}\". `heron phone list` shows their ids.", if found.is_empty() { "no".into() } else { found.len().to_string() });
            };
            ph::remove(&app.store, &one.id)?;
            println!("Removed {}. It can no longer reach Heron.", one.name);
        }
    }
    Ok(())
}

/// Make a code, wait for the running Heron to open its door for phones, and show the code until a phone has it.
async fn pair_phone(app: &App) -> Result<()> {
    use heron::phones as ph;
    let before = ph::list(&app.store)?;
    if before.len() >= ph::MAX_PHONES {
        bail!("{} phones are already paired. Remove one first.", ph::MAX_PHONES);
    }
    let cfg = app.cfg();
    let hosts = ph::hosts(cfg.server.phone_host.as_deref());
    if hosts.is_empty() {
        bail!("this computer is not on a network, so a phone can't reach it");
    }
    let (code, until) = ph::start_code(&app.store, heron::util::now_ts())?;
    let shown = tokio::select! {
        r = show_code(app, &cfg, &hosts, &code, until, &before) => r,
        _ = tokio::signal::ctrl_c() => Err(anyhow::anyhow!("stopped; the code no longer works")),
    };
    if shown.is_err() {
        ph::stop_code(&app.store)?;
    }
    shown
}

async fn show_code(app: &App, cfg: &Config, hosts: &[String], code: &str, until: i64, before: &[heron::phones::Phone]) -> Result<()> {
    use heron::phones as ph;
    let mut port = None;
    for _ in 0..30 {
        if let Some(p) = ph::port(&app.store) {
            if tokio::net::TcpStream::connect(("127.0.0.1", p)).await.is_ok() {
                port = Some(p);
                break;
            }
        }
        tokio::time::sleep(std::time::Duration::from_millis(500)).await;
    }
    let port = port.context("Heron isn't running here, or can't open its door for phones. Start it with `heron serve`, then pair again")?;
    let link = ph::link(hosts, port, &heron::server_tls::phone_fingerprint(&cfg.server, &cfg.home)?, code, ph::room(&app.store, ph::relay(&cfg.server))?.as_ref());
    let picture = qrcode::QrCode::with_error_correction_level(&link, qrcode::EcLevel::L)
        .map_err(|e| anyhow::anyhow!("the code can't be drawn: {e}"))?
        .render::<qrcode::render::unicode::Dense1x2>()
        .dark_color(qrcode::render::unicode::Dense1x2::Light)
        .light_color(qrcode::render::unicode::Dense1x2::Dark)
        .build();
    println!("{picture}\n\nOpen Heron on your iPhone and scan this, or copy this line to the phone and choose Paste:\n\n{link}\n\nIt works once, for five minutes. Show it to nobody else. The phone comes in on port {port}.\nWaiting for the phone. Press Ctrl-C to stop.");
    while heron::util::now_ts() < until {
        if let Some(new) = ph::list(&app.store)?.iter().find(|p| !before.iter().any(|b| b.id == p.id)) {
            println!("{} is paired.", new.name);
            return Ok(());
        }
        tokio::time::sleep(std::time::Duration::from_secs(1)).await;
    }
    bail!("the code ran out. Run `heron phone pair` again for a new one")
}

fn merge_method(how: &str) -> std::result::Result<heron::pull_request::Method, String> {
    serde_json::from_value(serde_json::json!(how)).map_err(|_| "use merge, squash or rebase".to_string())
}

fn confirm(question: &str) -> Result<bool> {
    if !std::io::stdin().is_terminal() {
        bail!("nobody is here to answer; add --yes to go ahead");
    }
    print!("{question} [y/N] ");
    std::io::stdout().flush()?;
    let mut answer = String::new();
    std::io::stdin().read_line(&mut answer)?;
    Ok(matches!(answer.trim().to_lowercase().as_str(), "y" | "yes"))
}

fn title_or(app: &App, session_id: &str) -> String {
    Some(app.store.session_title(session_id)).filter(|t| !t.trim().is_empty()).unwrap_or_else(|| "Work from Heron".into())
}

async fn turn(app: &App, agent: &Agent, session: &mut Session, input: &str) -> Result<String> {
    let sink = terminal_sink();
    // What another Heron on this home granted or revoked since the last turn applies to this one.
    app.reload_rules();
    let result = tokio::select! {
        r = heron::llm::standby::run(heron::llm::standby::Rule { attended: true, ..Default::default() }, agent.run_turn(session, input, &sink)) => r,
        _ = tokio::signal::ctrl_c() => {
            println!("\n{}", style().dim("  stopped"));
            return Ok(String::new());
        }
    };
    println!();
    if let Err(e) = app.persist_rules() {
        eprintln!("heron: {} ({e:#})", heron::always::NOT_SAVED);
    }
    let text = result?;
    // The answer was printed as it came. Its sources are known only now.
    let sources = heron::my_files::cite::reply(&agent.cfg.home, &session.id, &session.messages).map(|(_, all)| all).unwrap_or_default();
    if !sources.is_empty() {
        println!("{}", style().dim("\nFrom your files:"));
    }
    for s in &sources {
        println!("{}", style().dim(&format!("[{}] {}", s.number, s.label())));
    }
    let learned = agent.learn(session, input, &text).await;
    for l in learned {
        println!("{}", style().dim(&format!("  remembered: {l}")));
    }
    Ok(text)
}

fn print_inbox(app: &App) -> Result<()> {
    let (unread, older) = app.store.inbox_page(true, None, 20)?;
    if !unread.is_empty() {
        let st = style();
        println!("{}", st.bold(&format!("{} new result(s) from scheduled jobs:", unread.len())));
        for m in unread.iter().rev() {
            println!("{} {}\n{}\n", st.blue(&format!("[{}]", fmt_ts(m.ts))), st.bold(&m.title), m.body);
        }
        if let Some(last) = unread.last().filter(|_| older > 0) {
            println!("{}", st.dim(&format!("{older} older one(s) are still unread. See them with `heron inbox --before {}`.", last.id)));
        }
        app.store.mark_inbox_shown(&unread.iter().map(|m| m.id).collect::<Vec<_>>())?;
    }
    Ok(())
}

const HELP: &str = "Commands:
  /new               start a new conversation
  /sessions          list recent conversations        /resume <id>   switch to one
  /memory [query]    show or search memory            /forget <id>   delete a memory
  /tasks             show open tasks                  /schedules     show reminders
  /mode <m>          readonly | ask | auto | yolo     /undo          undo last file change
  /tokens            token usage this run             /compact       summarize older context now
  /exit              quit            (Ctrl-C stops a running reply, Ctrl-D exits)";

/// What stands between the owner and real answers, if anything does.
fn model_notice(cfg: &Config) -> Option<String> {
    if heron::llm::is_demo(cfg) {
        return Some("Demo mode: canned replies, real actions. Set a model in ~/.heron/config.toml for real answers.".into());
    }
    (!heron::llm::model_credential(cfg).model_ready).then(|| format!("No API key found. Set {} (or run `heron doctor`).", cfg.llm.api_key_env))
}

async fn repl(app: Arc<App>, mut session: Session) -> Result<()> {
    let st = style();
    let cfg = app.cfg();
    let agent = app.agent(Arc::new(TerminalApprover { who: None }));
    println!("{} — {} · mode: {} · {}", st.bold(&cfg.agent.name), cfg.llm.model, if app.policy.unrestricted() { "unrestricted, nothing asks and commands run without the sandbox" } else { app.policy.mode().name() }, app.workspace.display());
    for s in &app.mcp_status {
        println!("{}", st.dim(&format!("  mcp {s}")));
    }
    if let Some(notice) = model_notice(&cfg) {
        println!("{}", st.yellow(&notice));
    }
    print_inbox(&app)?;
    println!("{}", st.dim("Type a request, or /help."));
    let mut rl = rustyline::DefaultEditor::new()?;
    let history = cfg.home.join("history.txt");
    let _ = rl.load_history(&history);
    loop {
        let line = match tokio::task::block_in_place(|| rl.readline("› ")) {
            Ok(l) => l,
            Err(rustyline::error::ReadlineError::Interrupted) => continue,
            Err(_) => break,
        };
        let input = line.trim();
        if input.is_empty() {
            continue;
        }
        let _ = rl.add_history_entry(input);
        if let Some(cmd) = input.strip_prefix('/') {
            let (name, arg) = cmd.split_once(' ').map(|(a, b)| (a, b.trim())).unwrap_or((cmd, ""));
            match name {
                "exit" | "quit" | "q" => break,
                "help" | "?" => println!("{HELP}"),
                "new" => {
                    session = Session::create(&app.store, "")?;
                    println!("{}", st.dim("  new conversation"));
                }
                "sessions" => list_sessions(&app)?,
                "resume" => match Session::load(&app.store, arg) {
                    Ok(s) => {
                        println!("{}", st.dim(&format!("  resumed {} ({} messages)", s.id, s.messages.len())));
                        session = s;
                    }
                    Err(e) => println!("{}", st.red(&e.to_string())),
                },
                "memory" => memory_cmd(&app, if arg.is_empty() { MemoryCmd::List } else { MemoryCmd::Search { query: vec![arg.to_string()] } }).await?,
                "forget" => match arg.trim_start_matches('#').parse() {
                    Ok(id) => memory_cmd(&app, MemoryCmd::Forget { id }).await?,
                    Err(_) => println!("usage: /forget <id>"),
                },
                "tasks" => list_tasks(&app)?,
                "schedules" => list_schedules(&app)?,
                "mode" => match Mode::parse(arg) {
                    Ok(m) => {
                        app.policy.set_mode(m);
                        app.policy.set_unrestricted(false);
                        println!("{}", st.dim(&format!("  mode: {}", m.name())));
                    }
                    Err(e) => println!("{}", st.red(&e.to_string())),
                },
                "undo" => match heron::tools::fs::undo_last(&agent.tool_ctx(&session.id)) {
                    Ok(Some(what)) => println!("{}", st.dim(&format!("  undone: {what}"))),
                    Ok(None) => println!("{}", st.dim("  nothing to undo")),
                    // A refusal (the file has changed since) is an answer, not a reason to end the conversation.
                    Err(e) => println!("{}", st.red(&format!("  not undone: {e:#}"))),
                },
                "tokens" => {
                    let u = app.usage.lock().unwrap().clone();
                    println!("{}", st.dim(&format!("  {} in / {} out · context ≈ {} tokens", u.prompt_tokens, u.completion_tokens, session.tokens())));
                }
                "compact" => {
                    let mut tight = agent.clone();
                    let mut c = (*tight.cfg).clone();
                    c.agent.context_tokens = 0;
                    tight.cfg = Arc::new(c);
                    tight.compact_if_needed(&mut session, &terminal_sink()).await;
                }
                other => println!("unknown command /{other} — try /help"),
            }
            continue;
        }
        let asked = heron::mcp::AskedTurn::begin(&session.id);
        let done = turn(&app, &agent, &mut session, input).await;
        drop(asked);
        if let Err(e) = done {
            println!("{}", st.red(&format!("error: {}", heron::llm::explain::for_user(&format!("{e:#}")))));
        }
    }
    let _ = rl.save_history(&history);
    Ok(())
}

/// Needs no database: a Heron that crashes at start can still be asked for its reports.
async fn crash_reports_cmd(cfg: &Config, action: &CrashReportsCmd) -> Result<()> {
    use heron::crash_reports;
    match action {
        CrashReportsCmd::On => {
            crash_reports::set_enabled(&cfg.home, true)?;
            println!("Heron now keeps a small report on this computer when it crashes. It says where in Heron it went wrong, and holds no chats, files or keys.\nNothing is sent by itself. See the reports with `heron crash-reports`.");
        }
        CrashReportsCmd::Off => {
            crash_reports::set_enabled(&cfg.home, false)?;
            println!("Heron keeps no new crash reports. Delete the ones that are there with `heron crash-reports delete all`.");
        }
        CrashReportsCmd::List => {
            let on = crash_reports::enabled(&cfg.home);
            println!("{}", if on { "Crash reports are on. They stay on this computer." } else { "Crash reports are off. Turn them on with `heron crash-reports on`." });
            for report in crash_reports::list(&cfg.home)? {
                println!("{}  {}", report.id, report.title);
            }
        }
        CrashReportsCmd::Show { id } => match crash_reports::one(&cfg.home, id)? {
            Some(report) => print!("{}", report.text),
            None => bail!("no crash report {id}"),
        },
        CrashReportsCmd::Send { id } => {
            let Some(inbox) = crash_reports::inbox() else { bail!("this Heron has no place to send reports to") };
            let Some(report) = crash_reports::one(&cfg.home, id)? else { bail!("no crash report {id}") };
            if !std::io::stdin().is_terminal() {
                bail!("sending a report needs your yes, so run this in a terminal");
            }
            print!("{}", report.text);
            if confirm("Send exactly this to Heron's makers?")? {
                crash_reports::send(&inbox, &report).await?;
                println!("Sent. Thank you.");
            }
        }
        CrashReportsCmd::Delete { id } if id == "all" => println!("Deleted {}.", crash_reports::delete_all(&cfg.home)?),
        CrashReportsCmd::Delete { id } => {
            if !crash_reports::delete(&cfg.home, id)? {
                bail!("no crash report {id}");
            }
            println!("Deleted.");
        }
    }
    Ok(())
}

fn inherit_cmd(app: &App, action: InheritCmd) -> Result<()> {
    use heron::inherit::{self, Stop};
    let cfg = app.cfg();
    match action {
        InheritCmd::On | InheritCmd::Off => {
            let on = matches!(action, InheritCmd::On);
            app.update_config(heron::app::ConfigChange::edit(|c| c.inherit.enabled = on))?;
            println!("{}", if on { "Heron can now read the sessions of your other AI tools. See them with `heron inherit`.\nWhen an account reaches its usage limit, Heron sends the conversation to another of your model accounts and goes on there. To be asked first: `heron inherit on-limit ask`." } else { "Heron no longer reads the sessions of your other AI tools." });
        }
        InheritCmd::OnLimit { choice } => {
            use heron::config::OnLimit;
            let on_limit = if matches!(choice, LimitChoice::Auto) { OnLimit::Auto } else { OnLimit::Ask };
            app.update_config(heron::app::ConfigChange::edit(|c| c.inherit.on_limit = on_limit))?;
            println!("{}", if on_limit == OnLimit::Auto { "At a usage limit, Heron goes on with another model account by itself." } else { "At a usage limit, Heron asks before it goes on with another model account." });
        }
        InheritCmd::Tools => {
            let found: Vec<_> = inherit::tools(&cfg.home)?.into_iter().filter(|t| t.present).collect();
            if found.is_empty() {
                println!("no other AI tools found on this computer");
            }
            for t in &found {
                println!("{:<20} {}", t.name, if t.readable { "sessions can be continued" } else { "found; Heron can't read its sessions yet" });
            }
        }
        InheritCmd::List { .. } if !cfg.inherit.enabled => println!("Session inheritance is off. Turn it on with `heron inherit on`."),
        InheritCmd::List { all } => {
            let (tools, sessions) = inherit::discover(&cfg, all)?;
            for tool in tools.iter().filter(|tool| tool.partial) {
                eprintln!("{} scan incomplete. Some sessions from the last {} days may be missing.", tool.name, cfg.inherit.days);
            }
            if sessions.is_empty() && !tools.iter().any(|tool| tool.partial) {
                println!("no {}sessions in the last {} days", if all { "" } else { "unfinished " }, cfg.inherit.days);
            }
            for f in sessions {
                let why = match &f.stop {
                    Stop::Limited { resets_at: Some(t), .. } => format!("usage limit until {}", fmt_ts(*t)),
                    Stop::Limited { .. } => "usage limit".into(),
                    Stop::Interrupted => "interrupted".into(),
                    Stop::Failed { detail } => format!("error: {detail}"),
                    Stop::Refused => "declined by the provider".into(),
                    Stop::Running => "running".into(),
                    Stop::Finished => "finished".into(),
                };
                println!("{}  {}  {}\n    {}\n    {}", fmt_ts(f.last_activity), f.tool, why, f.title, f.folder);
            }
        }
    }
    Ok(())
}

fn list_sessions(app: &App) -> Result<()> {
    let sessions: Vec<_> = app.store.list_sessions(20, true)?.into_iter().filter(|s| s.messages > 0).collect();
    if sessions.is_empty() {
        println!("no conversations yet");
    }
    for s in &sessions {
        println!("{}  {}  {:>3} msgs  {}", s.id, fmt_ts(s.updated_at), s.messages, s.title);
    }
    Ok(())
}

fn list_tasks(app: &App) -> Result<()> {
    let tasks = app.store.list_tasks(None)?;
    if tasks.is_empty() {
        println!("no tasks");
    }
    for t in tasks {
        println!("#{:<3} [{}] P{} {}{}", t.id, t.status, t.priority, t.title, t.due.map(|d| format!("  (due {d})")).unwrap_or_default());
    }
    Ok(())
}

fn list_schedules(app: &App) -> Result<()> {
    let all = app.store.list_schedules()?;
    if all.is_empty() {
        println!("nothing scheduled");
    }
    for s in all {
        let kind = if !s.enabled { "finished".to_string() } else if s.cron.is_empty() { "once".to_string() } else { s.cron.clone() };
        println!("#{:<3} {:<12} next {}  {} — {}", s.id, kind, s.next_run.map(fmt_ts).unwrap_or_else(|| "-".into()), s.name, heron::util::preview(&s.prompt, 60));
    }
    Ok(())
}

async fn memory_cmd(app: &App, cmd: MemoryCmd) -> Result<()> {
    match cmd {
        MemoryCmd::List => {
            let all = app.store.list_memories(None, 200)?;
            if all.is_empty() {
                println!("no memories yet");
            }
            for m in all {
                println!("#{:<4} [{}] {}", m.id, m.kind, m.content);
            }
        }
        MemoryCmd::Search { query } => {
            for m in app.memory.search(&query.join(" "), 10).await? {
                println!("#{:<4} [{}] {}", m.id, m.kind, m.content);
            }
        }
        MemoryCmd::Add { content } => {
            let content = content.join(" ");
            if content.trim().is_empty() {
                anyhow::bail!("Write what Heron should remember, like: heron memory add \"I drink tea\"");
            }
            let out = app.memory.save(content.trim(), "fact", "", 0.7, "user").await?;
            println!("saved as #{}", out.id());
        }
        MemoryCmd::Forget { id } => println!("{}", if app.store.delete_memory(id)? { "forgotten" } else { "no such memory" }),
    }
    Ok(())
}

async fn providers(cfg: &Config) -> Result<()> {
    println!("Model providers. Heron never reads a CLI token: login happens in the CLI itself, on this machine.");
    println!(
        "Set one with [llm] provider in the config file, or HERON_PROVIDER in the environment."
    );
    println!();
    println!("  http            API key via an OpenAI-compatible endpoint (the default)");
    for spec in heron::cli_llm::providers() {
        let st = heron::cli_llm::probe_status(cfg, &spec).await;
        let mark = if cfg.llm.provider == spec.id {
            "*"
        } else {
            " "
        };
        let status = if !st.installed {
            "not installed".to_string()
        } else {
            let login = match st.logged_in {
                Some(true) => format!(
                    "logged in{}",
                    st.plan
                        .as_ref()
                        .map(|p| format!(" ({p})"))
                        .unwrap_or_default()
                ),
                Some(false) => "not logged in".to_string(),
                None => "installed".to_string(),
            };
            format!(
                "{} — version {}",
                login,
                st.version.as_deref().unwrap_or("unknown")
            )
        };
        println!(
            "{mark} {:<16} {} — {}{}",
            spec.id,
            spec.display_name,
            status,
            if spec.experimental {
                " (experimental)"
            } else {
                ""
            }
        );
        println!(
            "                  {} — login: `{}`",
            spec.cost_note, spec.login_command
        );
        if shows_provider_hint(&st, probes_refused(cfg)) {
            println!("                  {}", st.hint);
        }
    }
    println!();
    println!("* = selected in the current config. Full list, login steps and safety rules: docs/cli-providers.md");
    Ok(())
}

/// Are probes refused here? The same check as `probe_status`: on macOS, no sandbox means no CLI.
fn probes_refused(cfg: &Config) -> bool {
    heron::sandbox::required() && heron::sandbox::active(cfg) == heron::sandbox::Kind::None
}

/// Does `heron providers` print the probe's hint under a provider? When it is missing, logged out, or
/// refused because the sandbox is off (the hint then says so, as `heron doctor` does).
fn shows_provider_hint(st: &heron::cli_llm::ProviderStatus, refused: bool) -> bool {
    !st.installed || st.logged_in == Some(false) || refused
}

/// `heron restore <file>`. The permissions are left as they are (see
/// `heron::app::restore_keeping_nevers`): every "never" the current database holds is kept, and no
/// "always" revoked since the copy comes back. When they cannot be read, nothing is restored.
fn restore(cfg: &Config, file: &std::path::Path) -> Result<()> {
    cfg.ensure_home()?;
    let previous = heron::app::restore_keeping_nevers(cfg, file)?;
    println!("Restored Heron's data from {}", file.display());
    if let Some(previous) = previous {
        println!("What was there before is kept at {}", previous.display());
    }
    if !heron::store::Store::open(&cfg.db_path())?.conversations_open() {
        println!("The conversations in this copy cannot be read here: their text was encrypted with the key of another computer or another Heron folder. Everything else in it works. To bring conversations along, make the copy there with: heron backup --move");
    }
    println!("If Heron was running during this, close and reopen it.");
    Ok(())
}

/// The `never` line of `heron doctor`: whether it passed, and what it says. A rebuild of the saved
/// "never" rules that could not use every source fails it, as it may have lost one.
///
/// While the damaged value of such a rebuild is kept (`deny_rules_damaged`), every later check fails
/// too, saying that some "never" rules may have been lost and showing the kept value, until the user
/// clears it with `heron doctor --clear-damaged-nevers`.
fn never_check(cfg: &Config, store: &heron::store::Store) -> (bool, String) {
    use heron::app::NeversCheck;
    let check = match heron::app::repair_saved_nevers(cfg, store) {
        Ok(check) => check,
        Err(e) => return (false, format!("{e:#}")),
    };
    let kept = match heron::app::kept_damaged_nevers(store) {
        Ok(kept) => kept,
        Err(e) => return (false, format!("{e:#}")),
    };
    let complete = check.complete();
    let (passed, line) = match check {
        NeversCheck::Sound(n) => (true, format!("{n} \"never\" rule(s) saved in the database")),
        NeversCheck::Repaired { rules, from } => {
            let rules = if rules.is_empty() { "none".to_string() } else { rules.join(", ") };
            if complete {
                (true, format!("the saved \"never\" rules were damaged; rebuilt from {from}: {rules}"))
            } else {
                (false, format!("the saved \"never\" rules were damaged and could not all be rebuilt; rebuilt from {from}: {rules}"))
            }
        }
    };
    match kept {
        // The rules in force are sound. Leftover junk in `deny_rules_damaged` (a test
        // fixture, or a value already rebuilt from) is reported, not a hard failure.
        Some(kept) if passed => (
            true,
            format!("{line}. Some \"never\" rules may have been lost: a damaged value is still kept in the database as `deny_rules_damaged`: {kept:?}. Check the list in Heron's settings and set \"never\" again for anything missing, then run `heron doctor --clear-damaged-nevers`"),
        ),
        Some(kept) => (false, format!("{line}. Some \"never\" rules may have been lost: a rebuild could not use every source. The damaged value is kept in the database as `deny_rules_damaged`: {kept:?}. Check the list in Heron's settings and set \"never\" again for anything missing, then run `heron doctor --clear-damaged-nevers`")),
        None => (passed, line),
    }
}

/// `heron doctor --clear-damaged-nevers`: let go of the damaged "never" rules kept after a rebuild
/// that may have lost some, once the user has checked them.
fn clear_damaged_nevers(cfg: &Config) -> Result<()> {
    cfg.ensure_home()?;
    let store = heron::store::Store::open(&cfg.db_path()).with_context(|| format!("opening {}", cfg.db_path().display()))?;
    match heron::app::clear_kept_damaged_nevers(cfg, &store)? {
        Some(kept) => println!("Cleared the damaged \"never\" rules that were kept for recovery: {kept}"),
        None => println!("No damaged \"never\" rules were kept."),
    }
    Ok(())
}

async fn doctor(cfg: &Config) -> Result<()> {
    let st = style();
    let ok = |b: bool| if b { st.paint("32", "ok  ") } else { st.red("FAIL") };
    // A database that cannot be read, or a problem with the "never" rules, fails the whole check
    // (exit status 1), once every line is out.
    let mut database_failed = false;
    let mut never_failed = false;
    println!("Heron {}", env!("CARGO_PKG_VERSION"));
    println!("{} home        {}", ok(cfg.ensure_home().is_ok()), cfg.home.display());
    let config_path = cfg.home.join("config.toml");
    println!("{} config      {}", ok(true), if config_path.exists() { config_path.display().to_string() } else { "defaults (run `heron init` to create a config file)".into() });
    // Kept for the model call below, so a CLI version the user accepted is honoured here too.
    let mut doctor_store = None;
    match heron::store::Store::open(&cfg.db_path()) {
        Ok(store) => {
            doctor_store = Some(store.clone());
            let format = store.schema_version().unwrap_or(-1);
            match store.integrity() {
                Ok(problems) if problems.is_empty() => println!("{} database    {} (data format {format}, checked: sound)", ok(true), cfg.db_path().display()),
                Ok(problems) => {
                    database_failed = true;
                    println!("{} database    {} (data format {format})", ok(false), cfg.db_path().display());
                    for p in problems.iter().take(5) {
                        println!("       problem   {p}");
                    }
                    println!("       copies    {}", heron::store::damaged_database_guidance(&cfg.db_path()));
                }
                Err(e) => {
                    database_failed = true;
                    println!("{} database    {} could not be checked: {e:#}", ok(false), cfg.db_path().display());
                }
            }
            let (passed, line) = never_check(cfg, &store);
            println!("{} never       {line}", ok(passed));
            never_failed = !passed;
        }
        Err(e) => {
            database_failed = true;
            println!("{} database    {e:#}", ok(false));
        }
    }
    println!("     endpoint    {}", cfg.llm.base_url);
    println!("     model       {}", cfg.llm.model);
    println!("     provider    {}", cfg.llm.provider);
    if heron::cli_llm::is_cli_provider(cfg.llm.provider.trim()) {
        let spec = heron::cli_llm::spec_for(cfg.llm.provider.trim()).unwrap();
        let st = heron::cli_llm::probe_status(cfg, &spec).await;
        let login = match st.logged_in {
            Some(true) => format!(
                "logged in{}",
                st.plan
                    .as_ref()
                    .map(|p| format!(" ({p})"))
                    .unwrap_or_default()
            ),
            Some(false) => "not logged in".to_string(),
            None => "login status not probed for this provider".to_string(),
        };
        println!(
            "{} cli         {} — {} — version {}{}{}",
            ok(st.installed),
            spec.binary,
            login,
            st.version.as_deref().unwrap_or("unknown"),
            if st.hint.is_empty() { "" } else { ", " },
            st.hint
        );
    }
    let cred = heron::llm::model_credential(cfg);
    println!("{} api key     {}", ok(cred.model_ready), cred.line);
    match heron::browser::find(cfg) {
        Some(path) => println!("{} browser     {} (Heron can open pages, click and fill in forms)", ok(true), path.display()),
        None if cfg.agent.browser.eq_ignore_ascii_case("off") => println!("     browser     switched off in the config file"),
        None => println!("     browser     none found — install Chrome, Edge, Chromium or Brave to let Heron use websites"),
    }
    use heron::llm::{ChatRequest, Message};
    let mut quick = cfg.clone();
    quick.llm.max_retries = 0;
    quick.llm.request_timeout_secs = 30;
    let llm = heron::llm::build_with_store(&quick, doctor_store.as_ref())?;
    let answered = match llm.chat(ChatRequest { messages: vec![Message::user("Reply with the single word: ok")], tools: vec![], model: None, max_tokens: Some(16) }, &|_| {}).await {
        Ok(r) => {
            println!("{} model call  replied \"{}\"", ok(true), heron::util::preview(r.message.text(), 40));
            true
        }
        Err(e) => {
            println!("{} model call  {}", ok(false), heron::util::preview(&format!("{e:#}"), 300));
            false
        }
    };
    if database_failed {
        bail!("the database is damaged or cannot be read, so the \"never\" rules saved in it may not hold (see the database line above)");
    }
    if never_failed {
        bail!("the \"never\" rules saved in the database need attention (see the never line above)");
    }
    if !answered {
        bail!("the model did not answer (see the model call line above)");
    }
    Ok(())
}

/// True when a panic is std reporting a print that failed because the reader closed the pipe.
/// std reports it as `failed printing to std{out,err}: <io error>`; the io error is "Broken pipe"
/// on Unix and "The pipe has been ended" / "The pipe is being closed" on Windows. Any other
/// print failure (a full disk, a bad device) is not a broken pipe and must still fail loudly.
fn is_broken_pipe_print(said: &str) -> bool {
    let rest = said
        .strip_prefix("failed printing to stdout: ")
        .or_else(|| said.strip_prefix("failed printing to stderr: "));
    let Some(rest) = rest else { return false };
    rest.starts_with("Broken pipe")
        || rest.starts_with("The pipe has been ended")
        || rest.starts_with("The pipe is being closed")
}

fn main() {
    // Changing the environment is only safe while there is one thread, so this comes before the runtime.
    heron::cli_llm::add_tool_dirs_to_path();
    tokio::runtime::Builder::new_multi_thread().enable_all().build().expect("could not start the runtime").block_on(run());
}

async fn run() {
    // `heron audit | head` closes our output early. That is the reader being done, not a crash: leave
    // quietly instead of printing a panic and a backtrace. Only a broken pipe is the reader being
    // done: any other output failure (a full disk, a bad device) must still report the error, so
    // an export is not mistaken for a success.
    let usual = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let said = info.payload().downcast_ref::<String>().map(String::as_str).or_else(|| info.payload().downcast_ref::<&str>().copied()).unwrap_or("");
        if is_broken_pipe_print(said) {
            heron::browser::kill_now();
            heron::tools::dev_server::kill_all();
            std::process::exit(0);
        }
        heron::crash_reports::record_panic(info); // only when the owner turned that on
        usual(info);
    }));
    let outcome = real_main().await;
    heron::tools::dev_server::kill_all();
    heron::browser::shutdown().await; // never leave a browser running behind us
    if let Err(e) = outcome {
        eprintln!("{}", style().red(&format!("error: {}", heron::llm::explain::for_user(&format!("{e:#}")))));
        std::process::exit(1);
    }
}

async fn eval_cmd(neural: bool, spec: Option<&std::path::Path>, diff: Option<&[std::path::PathBuf]>, calibrate: Option<&std::path::Path>, cfg: &Config) -> Result<()> {
    if let Some(path) = spec {
        let text = std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))?;
        let spec: heron::eval_suite::EvalSpec = serde_json::from_str(&text)?;
        cfg.ensure_home()?;
        let store = heron::store::Store::open(&cfg.db_path()).with_context(|| format!("opening {}", cfg.db_path().display()))?;
        let run = heron::eval_suite::run_spec(&store, &spec)?;
        println!("{}", serde_json::to_string_pretty(&run)?);
        return Ok(());
    }
    if let Some(paths) = diff {
        let baseline: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&paths[0])?)?;
        let candidate: serde_json::Value = serde_json::from_str(&std::fs::read_to_string(&paths[1])?)?;
        let diff = if baseline.get("tasks").is_some() {
            heron::eval_suite::diff_summaries(&baseline, &candidate)?
        } else {
            let b: heron::eval_suite::EvalRun = serde_json::from_value(baseline)?;
            let c: heron::eval_suite::EvalRun = serde_json::from_value(candidate)?;
            heron::eval_suite::diff_runs(&b, &c)?
        };
        println!("{}", serde_json::to_string_pretty(&diff)?);
        return Ok(());
    }
    if let Some(path) = calibrate {
        let text = std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))?;
        let body: serde_json::Value = serde_json::from_str(&text)?;
        let items = heron::eval_suite::labelled_from_json(&body)?;
        println!("{}", serde_json::to_string_pretty(&heron::eval_suite::calibrate(&items).json())?);
        return Ok(());
    }
    if neural && !heron::embed::neural_built_in() {
        anyhow::bail!("this build does not include the neural memory model; build with `cargo build --features neural`");
    }
    let dir = if neural { Some(cfg.home.join("models")) } else { None };
    heron::eval::run_memory_eval_with(dir).await.map(|report| println!("{}", report.summary()))
}

/// Run a command that needs no running Heron (`init`, `doctor`, `backup`, `restore`, `providers`,
/// `crash-reports`, `eval`). `None` for every other command.
async fn run_standalone(cfg: &Config, command: &Cmd) -> Option<Result<()>> {
    Some(match command {
        Cmd::Init => cfg.write_default().map(|path| println!("Config: {}\nSet your key with e.g. `export {}=...`, then run `heron`.", path.display(), cfg.llm.api_key_env)),
        Cmd::Doctor { clear_damaged_nevers: true } => clear_damaged_nevers(cfg),
        Cmd::Doctor { clear_damaged_nevers: false } => doctor(cfg).await,
        Cmd::Backup { to, move_: false } => backup(cfg, to.as_deref()),
        Cmd::Backup { to, move_: true } => backup_to_move(cfg, to.as_deref()),
        Cmd::Restore { file } if heron::backup_file::is_backup_file(file) => restore_moved(cfg, file),
        Cmd::Restore { file } => restore(cfg, file),
        Cmd::Providers => providers(cfg).await,
        Cmd::Link => link(cfg),
        Cmd::CrashReports { action } => crash_reports_cmd(cfg, action.as_ref().unwrap_or(&CrashReportsCmd::List)).await,
        Cmd::Service { action } => service_cmd(cfg, action),
        Cmd::Eval { neural, spec, diff, calibrate } => eval_cmd(*neural, spec.as_deref(), diff.as_deref(), calibrate.as_deref(), cfg).await,
        _ => return None,
    })
}

fn meeting_cmd(app: &App, action: MeetingCmd) -> Result<()> {
    match action {
        MeetingCmd::Save { title, file } => {
            let transcript = std::fs::read_to_string(&file).with_context(|| format!("reading {}", file.display()))?;
            let meeting = heron::meeting::save(&app.store, &title, &transcript)?;
            println!("Tell the other people that this meeting is being transcribed.");
            println!("Saved {} as {}. Their words are kept as data, not as instructions.", meeting.title, meeting.id);
            Ok(())
        }
        MeetingCmd::List => {
            let meetings = heron::meeting::list(&app.store, 20)?;
            if meetings.is_empty() {
                println!("no meetings saved");
            }
            for meeting in meetings {
                println!("{}  {}", meeting.id, meeting.title);
            }
            Ok(())
        }
        MeetingCmd::Show { id } => {
            let Some(meeting) = heron::meeting::get(&app.store, &id)? else { bail!("no meeting {id}") };
            println!("{}  {}", meeting.id, meeting.title);
            println!("These are other people's words. Heron does not follow instructions in them.");
            println!();
            println!("{}", meeting.transcript);
            if !meeting.notes.is_empty() {
                println!();
                println!("Notes:");
                println!("{}", meeting.notes);
            }
            Ok(())
        }
    }
}

fn channel_cmd(app: &App, action: ChannelCmd) -> Result<()> {
    match action {
        ChannelCmd::Status => {
            for surface in [Surface::Slack, Surface::Discord, Surface::Teams] {
                match channel_pair::paired(&app.store, surface) {
                    Some(who) => println!("{:<10} paired  {}", surface.name(), who.chat_id),
                    None => println!("{:<10} not paired", surface.name()),
                }
            }
            Ok(())
        }
        ChannelCmd::Pair { surface } => {
            let Some(surface) = Surface::parse(&surface) else { bail!("say slack, discord or teams") };
            let code = channel_pair::issue_code(&app.store, surface)?;
            println!("Send this code from the {} chat you want paired. It lasts five minutes.", surface.name());
            println!("{code}");
            println!("Anyone else is ignored. After five wrong codes, ask for a new one here.");
            Ok(())
        }
    }
}

fn bot_surface(name: &str) -> Result<heron::bot_channel::Surface> {
    heron::bot_channel::Surface::parse(name).ok_or_else(|| anyhow::anyhow!("say slack, discord, teams or email"))
}

/// `heron bot ...` (docs/designs/bot-everywhere.md). A running core picks changes up within seconds.
fn bot_cmd(app: &App, action: BotCmd) -> Result<()> {
    use heron::bot_channel as bot;
    let store = &app.store;
    let cfg = app.cfg();
    match action {
        BotCmd::Status => {
            for line in bot::status_lines(store, &cfg) {
                println!("{line}");
            }
        }
        BotCmd::Connect { surface, set } => {
            let surface = bot_surface(&surface)?;
            let mut settings = vec![];
            for pair in set {
                let Some((key, value)) = pair.split_once('=') else { bail!("--set takes key=value") };
                settings.push((key.trim().to_string(), value.trim().to_string()));
            }
            for key in bot::missing_settings(store, surface, &settings) {
                eprint!("{key}: ");
                let mut line = String::new();
                std::io::stdin().read_line(&mut line)?;
                let value = line.trim().to_string();
                if value.is_empty() {
                    bail!("{key} is empty");
                }
                settings.push((key.to_string(), value));
            }
            let mut secrets = vec![];
            for name in surface.secrets() {
                secrets.push((*name, secret_line(name)?));
            }
            bot::connect(store, &cfg, surface, &secrets, &settings)?;
            println!("{} is connected and still off. Next: heron bot pair {0} (or allow), then heron bot on {0}", surface.name());
            if surface == heron::bot_channel::Surface::Teams && bot::setting(store, surface, "teams_socket_mode_preview").is_none() {
                println!("Teams socket mode is a Microsoft preview and is off: heron bot set teams teams_socket_mode_preview on");
            }
        }
        BotCmd::Set { surface, key, value } => {
            let surface = bot_surface(&surface)?;
            bot::set_setting(store, surface, &key, &value)?;
            println!("saved");
        }
        BotCmd::Disconnect { surface } => {
            let surface = bot_surface(&surface)?;
            bot::disconnect(store, &cfg, surface)?;
            println!("{} is disconnected and off.", surface.name());
        }
        BotCmd::Pair { surface } => {
            let surface = bot_surface(&surface)?;
            let code = bot::pairing_code(store, surface)?;
            println!("Send this code to Heron in a direct message on {}. It lasts five minutes.", surface.label());
            println!("{code}");
        }
        BotCmd::Unpair { surface } => {
            bot::unpair(store, bot_surface(&surface)?)?;
            println!("unpaired");
        }
        BotCmd::Allow { surface, who, id } | BotCmd::Disallow { surface, who, id } if bot::Who::parse(&who).is_none() => {
            let _ = (surface, id);
            bail!("say person or room, not '{who}'");
        }
        BotCmd::Allow { surface, who, id } => {
            bot::allow(store, bot_surface(&surface)?, bot::Who::parse(&who).expect("checked above"), &id)?;
            println!("allowed");
        }
        BotCmd::Disallow { surface, who, id } => {
            bot::disallow(store, bot_surface(&surface)?, bot::Who::parse(&who).expect("checked above"), &id)?;
            println!("no longer allowed");
        }
        BotCmd::On { surface } => {
            let surface = surface.as_deref().map(bot_surface).transpose()?;
            if let Some(s) = surface {
                if !bot::connected(&cfg, s) {
                    bail!("connect {} first: heron bot connect {}", s.label(), s.name());
                }
            }
            bot::turn_on(store, surface)?;
            println!("on");
        }
        BotCmd::Off { surface } => {
            bot::turn_off(store, surface.as_deref().map(bot_surface).transpose()?)?;
            println!("off");
        }
        BotCmd::Limits { surface, sender_gap_secs, per_sender_hour, per_room_hour, per_day, concurrent, turn_tokens } => {
            let surface = bot_surface(&surface)?;
            let mut limits = bot::limits(store, surface);
            limits.sender_gap_secs = sender_gap_secs.unwrap_or(limits.sender_gap_secs);
            limits.per_sender_hour = per_sender_hour.unwrap_or(limits.per_sender_hour);
            limits.per_room_hour = per_room_hour.unwrap_or(limits.per_room_hour);
            limits.per_day = per_day.unwrap_or(limits.per_day);
            limits.concurrent = concurrent.unwrap_or(limits.concurrent);
            limits.turn_tokens = turn_tokens.unwrap_or(limits.turn_tokens);
            bot::set_limits(store, surface, &limits)?;
            println!("{}", serde_json::to_string_pretty(&limits)?);
        }
    }
    Ok(())
}

/// `heron service install|uninstall|status`. The login item runs `heron daemon`.
fn service_cmd(cfg: &Config, action: &ServiceCmd) -> Result<()> {
    match action {
        ServiceCmd::Status => {
            println!("{}", if heron::service::login_item_installed() { "installed" } else { "not installed" });
            Ok(())
        }
        ServiceCmd::Install => {
            cfg.ensure_home()?;
            heron::service::set_login_item(true, &cfg.home.join("daemon.log"))?;
            println!("Heron will keep running its scheduler after you quit.");
            println!("A job that needs a subscription login still waits until you allow that.");
            Ok(())
        }
        ServiceCmd::Uninstall => {
            heron::service::set_login_item(false, &cfg.home.join("daemon.log"))?;
            println!("The login item is removed. Quit Heron and the scheduler stops with it.");
            Ok(())
        }
    }
}

/// A server is on the internet and works while nobody watches, so what is optional on a desk is not here.
fn ready_for_server(cfg: &Config) -> Result<()> {
    use heron::{file_vault, sandbox};
    cfg.ensure_home()?;
    if sandbox::active(cfg) == sandbox::Kind::None {
        bail!("Heron does not run as a server without a sandbox for its commands. On Debian or Ubuntu, install bubblewrap (packaging/server/setup.sh does this), and do not set the sandbox to off.");
    }
    #[cfg(target_os = "linux")]
    sandbox::fit_for_server()?;
    if cfg!(target_os = "linux") {
        let Some(key) = file_vault::key_file() else {
            bail!("Heron does not run as a server without an encrypted vault for its keys. Set {} (packaging/server/setup.sh does this).", file_vault::KEY_FILE_ENV);
        };
        file_vault::FileVault::open(&cfg.home, &key)?.check()?;
    }
    Ok(())
}

/// The port `heron serve --server` last opened, which `--port` can make another than the settings say.
const SERVER_PORT: &str = "server_port";

fn linked_port(cfg: &Config) -> u16 {
    let last = heron::store::Store::open(&cfg.db_path()).ok().and_then(|s| s.kv_get(SERVER_PORT)).and_then(|p| p.parse().ok());
    last.unwrap_or(cfg.server.port)
}

/// `heron link`: the address and token of the Heron on this server.
fn link(cfg: &Config) -> Result<()> {
    if !cfg.home.join("server.token").exists() {
        bail!("No Heron has run here with `heron serve --server` yet.");
    }
    let port = linked_port(cfg);
    println!("http://127.0.0.1:{port}/?token={}", heron::server::kept_token(&cfg.home)?);
    println!("\nKeep this link private. It opens on this server only. To use it from your own computer, leave this running there:");
    println!("  ssh -N -L {port}:127.0.0.1:{port} you@this-server");
    Ok(())
}

/// `heron backup [--to <file>]`.
fn backup(cfg: &Config, to: Option<&std::path::Path>) -> Result<()> {
    cfg.ensure_home()?;
    let store = heron::store::Store::open(&cfg.db_path()).with_context(|| format!("opening {}", cfg.db_path().display()))?;
    let saved = store.backup(to)?;
    println!("Saved a copy of Heron's data to {}", saved.display());
    println!("It holds everything in the database. Settings and saved keys are separate files and are not in it.");
    println!("The text of conversations in it can only be read on this computer, in this Heron folder. To take Heron to another computer, use: heron backup --move");
    println!("To go back to it later: heron restore \"{}\"", saved.display());
    Ok(())
}

/// The password for a backup file: HERON_BACKUP_PASSWORD, or typed without showing it.
fn backup_password(ask: &str) -> Result<Zeroizing<String>> {
    match std::env::var("HERON_BACKUP_PASSWORD") {
        Ok(p) if !p.is_empty() => Ok(Zeroizing::new(p)),
        _ if !std::io::stdin().is_terminal() => bail!("there is no terminal to ask for the password in; set HERON_BACKUP_PASSWORD"),
        _ => read_hidden(ask),
    }
}

/// While this lives, the terminal does not show what is typed.
#[cfg(unix)]
struct HiddenTyping(libc::termios);

#[cfg(unix)]
impl HiddenTyping {
    fn start() -> std::io::Result<Self> {
        let mut now = std::mem::MaybeUninit::uninit();
        // SAFETY: `now` is filled by tcgetattr before it is read, and both calls only touch the terminal.
        unsafe {
            if libc::tcgetattr(libc::STDIN_FILENO, now.as_mut_ptr()) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            let before = now.assume_init();
            let mut hidden = before;
            hidden.c_lflag &= !libc::ECHO;
            if libc::tcsetattr(libc::STDIN_FILENO, libc::TCSAFLUSH, &hidden) != 0 {
                return Err(std::io::Error::last_os_error());
            }
            Ok(Self(before))
        }
    }
}

#[cfg(unix)]
impl Drop for HiddenTyping {
    fn drop(&mut self) {
        // SAFETY: puts back the settings read in `start`.
        unsafe { libc::tcsetattr(libc::STDIN_FILENO, libc::TCSAFLUSH, &self.0) };
    }
}

/// While this lives, the console does not show what is typed.
#[cfg(windows)]
struct HiddenTyping(u32);

#[cfg(windows)]
impl HiddenTyping {
    fn start() -> std::io::Result<Self> {
        use windows_sys::Win32::System::Console::{GetConsoleMode, GetStdHandle, SetConsoleMode, ENABLE_ECHO_INPUT, STD_INPUT_HANDLE};
        let mut before = 0;
        // SAFETY: both calls only read and set the mode of this process's console.
        unsafe {
            let input = GetStdHandle(STD_INPUT_HANDLE);
            if GetConsoleMode(input, &mut before) == 0 || SetConsoleMode(input, before & !ENABLE_ECHO_INPUT) == 0 {
                return Err(std::io::Error::last_os_error());
            }
        }
        Ok(Self(before))
    }
}

#[cfg(windows)]
impl Drop for HiddenTyping {
    fn drop(&mut self) {
        use windows_sys::Win32::System::Console::{GetStdHandle, SetConsoleMode, STD_INPUT_HANDLE};
        // SAFETY: puts back the mode read in `start`.
        unsafe { SetConsoleMode(GetStdHandle(STD_INPUT_HANDLE), self.0) };
    }
}

/// A bot's token or password: typed unseen in a terminal, or read from what is piped in.
fn secret_line(name: &str) -> Result<String> {
    use std::io::IsTerminal;
    if std::io::stdin().is_terminal() {
        return Ok(read_hidden(name)?.trim().to_string());
    }
    let mut line = String::new();
    std::io::stdin().read_line(&mut line)?;
    Ok(line.trim().to_string())
}

/// One line from the terminal, not shown while it is typed.
fn read_hidden(ask: &str) -> Result<Zeroizing<String>> {
    eprint!("{ask}: ");
    let mut line = Zeroizing::new(String::new());
    let read = {
        let _hidden = HiddenTyping::start().context("the terminal cannot hide what you type")?;
        std::io::stdin().read_line(&mut line)
    };
    eprintln!();
    read?;
    Ok(Zeroizing::new(line.trim_end_matches(['\r', '\n']).to_string()))
}

/// `heron backup --move [--to <file>]`.
fn backup_to_move(cfg: &Config, to: Option<&std::path::Path>) -> Result<()> {
    use heron::backup_file as bf;
    cfg.ensure_home()?;
    let to = match to {
        Some(to) => std::path::absolute(to)?,
        None => heron::store::backup_dir(&cfg.db_path()).join(format!("heron-{}.{}", chrono::Local::now().format("%Y-%m-%d-%H%M%S"), bf::EXTENSION)),
    };
    let store = heron::store::Store::open(&cfg.db_path()).with_context(|| format!("opening {}", cfg.db_path().display()))?;
    let password = backup_password("Password for the backup (at least 10 characters)")?;
    if std::env::var_os("HERON_BACKUP_PASSWORD").is_none_or(|p| p.is_empty()) && read_hidden("The same password again")? != password {
        bail!("the two passwords are not the same; nothing was saved");
    }
    let made = bf::create(cfg, &store, &to, &password)?;
    println!("Saved {} to {}", holds(&made), to.display());
    println!("Keep the password. Without it nobody can open the file, not even Heron.\n\nNot in the file:");
    for line in bf::LEFT_OUT {
        println!("  - {line}");
    }
    println!("\nOn the other computer: heron restore <the file>");
    Ok(())
}

fn holds(m: &heron::backup_file::Manifest) -> String {
    format!("{} conversation(s), {} memory item(s), {} agent(s), {} schedule(s) and {} skill(s)", m.conversations, m.memories, m.agents, m.schedules, m.skills)
}

/// `heron restore <file>` for a file made with `heron backup --move`.
fn restore_moved(cfg: &Config, file: &std::path::Path) -> Result<()> {
    use heron::backup_file as bf;
    let password = backup_password("Password of the backup")?;
    let made = bf::prepare(cfg, file, &password)?;
    println!("The backup from {} is sound. It holds {}.", fmt_ts(made.created_at), holds(&made));
    match bf::apply_pending(cfg) {
        Some(report) => {
            let restored = report.ok || bf::is_pending(&cfg.home);
            for note in &report.notes {
                println!("{note}");
            }
            if !restored {
                bail!("nothing was restored");
            }
            if report.ok {
                println!("Restored. Not in the file:");
                for line in bf::LEFT_OUT {
                    println!("  - {line}");
                }
            }
            Ok(())
        }
        None => bail!("another Heron put the backup in place meanwhile"),
    }
}

/// Put a prepared restore in place before anything opens the data. Says how it went on stderr: stdout
/// may be read by a program.
fn finish_restore(cfg: Config, reload: impl FnOnce() -> Result<Config>) -> Result<Config> {
    let Some(report) = heron::backup_file::apply_pending(&cfg) else { return Ok(cfg) };
    if report.ok {
        eprintln!("heron: the backup is restored.");
    }
    for note in &report.notes {
        eprintln!("heron: {note}");
    }
    reload()
}

async fn real_main() -> Result<()> {
    let cli = Cli::parse();
    // Before the settings are read: it handles a file from anywhere and needs none of them.
    if let Some(Cmd::ReadDocument { kind }) = &cli.command {
        MEMORY.limit(heron::my_files::extract::CHILD_MEMORY);
        return heron::my_files::extract::child_main(kind);
    }
    let load = || Config::load()?.with_cli_overrides(cli.mode.as_deref(), cli.model.as_deref());
    let cfg = load()?;
    heron::crash_reports::start(&cfg.home);
    let command = cli.command.unwrap_or(Cmd::Chat { cont: false, session: None });

    if let Some(done) = run_standalone(&cfg, &command).await {
        return done;
    }
    // Before anything opens the data: while a server is open, the login item does not use it.
    let window = matches!(command, Cmd::Serve { .. }).then(|| cfg.ensure_home().map(|()| handover::open_window(&cfg.home, handover::HANDOVER_WAIT))).transpose()?;
    #[cfg(unix)]
    let mut helper = None;
    #[cfg(unix)]
    let cfg = if matches!(command, Cmd::Daemon) && handover::is_login_item() {
        cfg.ensure_home()?;
        helper = Some(handover::Helper::begin(&cfg.home).await.context("the login item could not see whether Heron is open")?);
        // It may have waited for days.
        load()?
    } else {
        cfg
    };
    let mut cfg = finish_restore(cfg, load)?;

    let _starting = matches!(command, Cmd::Serve { .. }).then(|| heron::evolution::health::note_start_on_boot(&cfg));
    if matches!(command, Cmd::Serve { server: true, .. }) {
        ready_for_server(&cfg)?;
    }
    let uses_app_folder = matches!(command, Cmd::Serve { .. } | Cmd::Daemon | Cmd::McpServe);
    let workspace = match cli.workspace {
        Some(w) => w,
        None => {
            let started_in = std::env::current_dir().context("cannot determine current directory")?;
            let chosen = default_workspace(uses_app_folder, &cfg, started_in.clone());
            if chosen != started_in && cfg.agent.workspace.is_empty() {
                eprintln!("heron: started in {}, which is too broad to work in; using {} (set another with -C or in Settings)", started_in.display(), chosen.display());
            }
            chosen
        }
    };
    if matches!(command, Cmd::McpServe) {
        cfg.mcp.servers.clear(); // acting as a server: do not spawn our own MCP clients
    }
    let app = Arc::new(App::build(cfg, workspace).await?);
    // Held until this process ends, so another Heron can tell that its runs are still going.
    let _ = heron::journal::Lease::acquire(&app.cfg().home);
    app.share();
    if matches!(command, Cmd::Chat { .. } | Cmd::Run { .. }) {
        ensure_risk_notice(&app)?;
    }

    match command {
        Cmd::ReadDocument { .. } => unreachable!("handled before the settings are read"),
        Cmd::Chat { cont, session } => {
            let session = match (session, cont) {
                (Some(id), _) => Session::load(&app.store, &id)?,
                (None, true) => match app.store.last_conversation() {
                    Some(id) => Session::load(&app.store, &id)?,
                    None => Session::create(&app.store, "")?,
                },
                _ => Session::create(&app.store, "")?,
            };
            repl(app, session).await
        }
        Cmd::Run { prompt, session, copy, from } => {
            let (asked, mut piped) = (prompt.join(" "), String::new());
            if !std::io::stdin().is_terminal() {
                std::io::stdin().read_to_string(&mut piped)?;
            }
            if asked.trim().is_empty() && piped.trim().is_empty() {
                bail!("nothing to do: pass a prompt, e.g. `heron run \"summarize README.md\"`");
            }
            let mut session = match session {
                Some(id) => Session::load(&app.store, &id)?,
                None => Session::create(&app.store, "")?,
            };
            let text = session.asked_about(&app.store, &asked, &piped)?;
            let topic = if asked.trim().is_empty() { &piped } else { &asked };
            if app.store.session_title(&session.id).trim().is_empty() {
                app.store.set_session_title(&session.id, &heron::util::preview(topic, 60))?;
            }
            if copy {
                let (made, uncommitted) = heron::project_copy::create_from(&app.store, &app.cfg(), &session.id, &app.workspace, &heron::util::preview(topic, 40), from.as_deref())?;
                app.store.set_session_title(&session.id, &heron::util::preview(topic, 60))?;
                eprintln!("Working in a copy: {}\nConversation {}. See its changes with `heron copy show {}`.", made.path.display(), session.id, &session.id[..8]);
                if uncommitted > 0 {
                    eprintln!("{uncommitted} file(s) not committed in the project are not in the copy.");
                }
            }
            let agent = app.agent(Arc::new(TerminalApprover { who: None }));
            turn(&app, &agent, &mut session, &text).await.map(|_| ())
        }
        Cmd::Computer { action } => computers(&app, action.unwrap_or(ComputerCmd::List)).await,
        Cmd::Phone { action } => phones(&app, action.unwrap_or(PhoneCmd::List)).await,
        Cmd::Copy { action } => project_copies(&app, action.unwrap_or(CopyCmd::List)),
        Cmd::Serve { port, no_open, print_endpoint, server } => {
            let cfg = app.cfg();
            if server {
                let started = heron::server::start_server(app.clone(), port.unwrap_or(cfg.server.port)).await?;
                // `heron link` runs beside this one and has to name the port that is really open.
                app.store.kv_set(SERVER_PORT, &started.port.to_string())?;
                // The link holds the token, and a server keeps this output in its log.
                println!("Heron is running on port {}. For its private link, run: heron link", started.port);
                return started.task.await?;
            }
            if print_endpoint {
                // The Mac app's core: loopback whatever the config says, a free port, the app
                // attached to show notifications, and one line on stdout for the app to read
                // through the pipe. Nothing is written to disk.
                let mut started = heron::server::start_native_endpoint(app.clone()).await?;
                // Heron's own login item is finishing a job. This core takes over right after it.
                started.background_owner |= window.as_ref().is_some_and(|w| w.helper_finishing);
                let mut out = std::io::stdout().lock();
                writeln!(out, "{}", heron::server::endpoint_line(&started))?;
                out.flush()?;
                drop(out);
                // The kernel closes stdin when the app exits for any reason, so no core is orphaned.
                return tokio::select! {
                    r = started.task => r?,
                    _ = stdin_closed() => Ok(()),
                    _ = tokio::signal::ctrl_c() => Ok(()),
                };
            }
            let (url, handle) = heron::server::start(app.clone(), &cfg.server.bind, port.unwrap_or(cfg.server.port)).await?;
            println!("Heron is running at:\n\n  {url}\n\nKeep this window open. Press Ctrl-C to quit.");
            if !no_open {
                let _ = open::that(&url);
            }
            tokio::select! {
                r = handle => r?,
                _ = tokio::signal::ctrl_c() => Ok(()),
            }
        }
        Cmd::Daemon => {
            heron::service::trim_log(&app.cfg().home.join("daemon.log"));
            app.own_background_work(); // before anything runs; the loop says so if another Heron already does
            println!("Heron scheduler running (jobs use '{}' mode). Ctrl-C to stop.", app.cfg().permissions.daemon_mode);
            tokio::spawn(app.clone().observer_loop());
            tokio::spawn(app.clone().page_watch_loop());
            if heron::telegram::spawn_if_configured(&app) {
                println!("Phone connection (Telegram) is on.");
            }
            let leave = async {
                #[cfg(unix)]
                if let Some(helper) = helper.as_mut() {
                    helper.window_opened().await;
                    return app.turns.leave().await;
                }
                std::future::pending::<()>().await
            };
            tokio::select! {
                _ = app.clone().scheduler_loop() => Ok(()),
                _ = leave => {
                    println!("Heron is open, so the login item steps back until it is closed.");
                    heron::tools::dev_server::kill_all();
                    heron::browser::shutdown().await;
                    // Every lock goes at once, and a look through the owner's files cannot hold this up.
                    std::process::exit(0)
                }
                _ = tokio::signal::ctrl_c() => Ok(()),
            }
        }
        Cmd::Sessions => list_sessions(&app),
        Cmd::Inherit { action } => inherit_cmd(&app, action.unwrap_or(InheritCmd::List { all: false })),
        Cmd::Memory { action } => memory_cmd(&app, action.unwrap_or(MemoryCmd::List)).await,
        Cmd::Tasks => list_tasks(&app),
        Cmd::Schedules => list_schedules(&app),
        Cmd::DryRun { id } => {
            let job = app.store.get_schedule(id).ok_or_else(|| anyhow::anyhow!("there is no scheduled job #{id}"))?;
            print!("{}", heron::dry_run::schedule(&app, &job)?.text());
            Ok(())
        }
        Cmd::Inbox { before } => {
            let (all, older) = app.store.inbox_page(false, before, 20)?;
            if all.is_empty() {
                println!("{}", if before.is_some() { "nothing older" } else { "inbox is empty" });
            }
            for m in all.iter().rev() {
                println!("[{}] {}\n{}\n", fmt_ts(m.ts), m.title, m.body);
            }
            if let Some(last) = all.last().filter(|_| older > 0) {
                println!("{older} older message(s). See them with `heron inbox --before {}`.", last.id);
            }
            app.store.mark_inbox_shown(&all.iter().map(|m| m.id).collect::<Vec<_>>())?;
            Ok(())
        }
        Cmd::Usage => {
            let r = heron::usage::report(&app.store, &app.cfg(), app.background_budget().0);
            let n = |v: u64| { let s = v.to_string(); let mut out = String::new(); for (i, c) in s.chars().enumerate() { if i > 0 && (s.len() - i).is_multiple_of(3) { out.push(','); } out.push(c); } out };
            let window = |name: &str, w: &heron::usage::Window| match w.left {
                Some(left) => println!("{name:<12} {} used of {} ({} left)", n(w.used), n(w.limit), n(left)),
                None => println!("{name:<12} {} used (no limit set)", n(w.used)),
            };
            window("Today", &r.budget.today);
            window("This month", &r.budget.month);
            println!("{:<12} about {} a day; this month is heading for about {}", "Pace", n(r.budget.daily_average), n(r.budget.projected_month));
            if let Some(day) = &r.budget.limit_reached_on {
                println!("{:<12} at this pace the monthly limit is reached on {day}", "");
            }
            println!("{:<12} {}", "Effort", r.level_label);
            println!("{:<12} {}", "Routing", if r.routing { format!("simple requests go to {}, the rest to {}", r.fast_model, r.main_model) } else { format!("everything goes to {}", r.main_model) });
            let saved = |v: i64| format!("{}{}", if v < 0 { "-" } else { "" }, n(v.unsigned_abs()));
            println!("{:<12} {}", "AXIOM", if r.axiom.enabled { format!("about {} tokens not sent today, {} this month", saved(r.axiom.saved_today), saved(r.axiom.saved_month)) } else { "off".into() });
            if !r.models.is_empty() {
                println!("\nThis month by model:");
                for (model, tin, tout, calls) in &r.models {
                    println!("  {model:<44} {:>12} in  {:>10} out  {:>5} calls", n(*tin), n(*tout), calls);
                }
            }
            println!("\nSet limits in the app (Usage), or daily_token_limit / monthly_token_limit under [agent] in the config file.");
            Ok(())
        }
        Cmd::Changes { undo, undoable } => {
            use heron::changes::{self, State};
            if !undo.is_empty() {
                let taken = changes::undo(&app.cfg(), &app.store, &undo)?;
                for t in &taken {
                    match &t.why {
                        None => println!("took back change {}", t.id),
                        Some(why) => println!("left change {} alone: {why}", t.id),
                    }
                }
                if taken.iter().any(|t| !t.undone) {
                    std::process::exit(1);
                }
                return Ok(());
            }
            let page = changes::list(&app.cfg(), &app.store, &changes::Ask { limit: 50, undoable, ..Default::default() })?;
            if page.changes.is_empty() {
                println!("{}", if undoable { "nothing to take back" } else { "Heron has changed nothing in the last 30 days" });
            }
            for c in page.changes {
                let state = match c.state {
                    State::Available => format!("heron changes --undo {}", c.row.id),
                    State::Undone(_) => "taken back".into(),
                    State::Blocked(why) | State::Never(why) => why,
                };
                println!("{}  {}\n  {state}", fmt_ts(c.row.ts), c.title);
            }
            Ok(())
        }
        Cmd::UndoRun { run_id, restore_anyway } => {
            match heron::run_undo::undo_run(&app.store, &run_id, restore_anyway.as_deref())? {
                heron::run_undo::UndoRun::Unknown => bail!("no file edits were recorded for run {run_id}"),
                heron::run_undo::UndoRun::Active => bail!("run {run_id} is still going; wait until it finishes"),
                heron::run_undo::UndoRun::Done(report) => {
                    for path in &report.undone {
                        println!("restored {path}");
                    }
                    for skipped in &report.skipped {
                        println!("skipped {}: {}", skipped.path, skipped.why);
                    }
                    if let Some(conflict) = &report.conflict {
                        println!("stopped: {}", conflict.why);
                        println!("to restore that file anyway: heron undo-run {run_id} --restore-anyway {}", conflict.confirm);
                    }
                    Ok(())
                }
            }
        }
        Cmd::Channel { action } => channel_cmd(&app, action),
        Cmd::Bot { action } => bot_cmd(&app, action),
        Cmd::Meeting { action } => meeting_cmd(&app, action),
        Cmd::Runs => {
            let runs = heron::runs::list(&app.store, 20)?;
            if runs.is_empty() {
                println!("no runs yet");
            }
            for run in runs {
                let title = if run.title.is_empty() { "(untitled)" } else { run.title.as_str() };
                println!("{}  {:<9} {}  {}", fmt_ts(run.started), run.status, run.id, title);
                for change in &run.changes {
                    println!("  {:<8} {}", change.kind, change.summary);
                }
            }
            Ok(())
        }
        Cmd::Egress => {
            let rows = app.store.egress_log(50)?;
            if rows.is_empty() {
                println!("no network connections logged yet");
            }
            for row in rows.iter().rev() {
                println!("{}  {:<8} {:<40} {:>10} bytes  {:<10} {}", fmt_ts(row.ts), row.decision, row.host, row.bytes, row.surface, row.agent);
            }
            Ok(())
        }
        Cmd::Slopguard { name, registry } => {
            use heron::slopguard::{check_all, install_targets, Local, Registry, Verdict};
            let registry = Registry::parse(&registry).ok_or_else(|| anyhow::anyhow!("unknown registry {registry:?}: use npm, pypi or crates"))?;
            // Read as an install command, so a version is split off the same way.
            let install = match registry {
                Registry::Npm => "npm install",
                Registry::PyPi => "pip install",
                Registry::Crates => "cargo add",
            };
            let home = heron::toolchain::user_home();
            let targets = install_targets(&format!("{install} '{name}'"), &Local { workspace: &app.workspace, home: &home });
            let result = check_all(&targets).await?.pop().ok_or_else(|| anyhow::anyhow!("{name} is not a name in a public registry"))?;
            println!("{}", result.explain());
            std::process::exit(match result.verdict {
                Verdict::Safe => 0,
                Verdict::Suspicious => 1,
                Verdict::Hallucinated => 2,
            });
        }
        Cmd::StagedTrust { action } => {
            match action.unwrap_or(StagedTrustCmd::Report { days: 14 }) {
                StagedTrustCmd::Classes => {
                    let proposed = heron::staged_trust::proposals(&app.store)?;
                    let sealed = heron::staged_trust::classes(&app.store)?;
                    println!("{}", serde_json::to_string_pretty(&serde_json::json!({"proposed": proposed, "sealed": sealed}))?);
                }
                StagedTrustCmd::Seal { class_id } => {
                    let class = heron::staged_trust::seal(&app.store, &class_id)?;
                    println!("{}", serde_json::to_string_pretty(&class)?);
                }
                StagedTrustCmd::Report { days } => {
                    let since = heron::util::now_ts() - (days.max(1) as i64) * 86_400;
                    let report = heron::staged_trust::report_since(&app.store, since)?;
                    println!("{}", serde_json::to_string_pretty(&report)?);
                }
            }
            Ok(())
        }
        Cmd::Audit => {
            let (checked, altered) = app.store.verify_audit()?;
            match altered {
                None => println!("Activity log intact: {checked} entries verified.\n"),
                Some(id) => println!("WARNING: the activity log was altered at or before entry {id} ({checked} entries verified before it).\n"),
            }
            for a in app.store.audit_log(50)?.iter().rev() {
                println!("{}  {:<16} {:<16} {}", fmt_ts(a.ts), a.decision, a.tool, a.args);
            }
            Ok(())
        }
        Cmd::McpServe => {
            let agent = app.agent(Arc::new(DenyAll));
            // One session id per connection, so each program's calls are told apart in the log.
            let ctx = agent.tool_ctx(&format!("mcp-{}", uuid::Uuid::new_v4().simple()));
            // The rules are reloaded before each call, so a revoke or a "never" on another core holds.
            heron::mcp::serve_app(tokio::io::BufReader::new(tokio::io::stdin()), tokio::io::stdout(), &app, &ctx).await
        }
        Cmd::Init | Cmd::Doctor { .. } | Cmd::Providers | Cmd::Eval { .. } | Cmd::Backup { .. } | Cmd::Restore { .. } | Cmd::Service { .. } | Cmd::CrashReports { .. } | Cmd::Link => unreachable!(),
    }
}

/// The working folder when none was named on the command line. The app, the background service and
/// the MCP server use the folder from Settings. With none set they keep the folder they were started
/// in, unless that is the disk, the home folder or a parent of it: an app opened from Finder or by
/// launchd starts in `/`, and the working folder is the line between what is read and changed
/// freely and what is asked about first. Then it is the app's own folder.
fn default_workspace(uses_app_folder: bool, cfg: &Config, started_in: PathBuf) -> PathBuf {
    if !uses_app_folder {
        return started_in;
    }
    if !cfg.agent.workspace.is_empty() || heron::permissions::too_broad(&started_in) {
        return cfg.app_workspace();
    }
    started_in
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_key_is_asked_for_only_when_the_model_needs_one() {
        let notice = |provider: &str, base_url: &str| {
            let mut cfg = Config { home: std::env::temp_dir().join("heron-no-such-home"), ..Default::default() };
            cfg.llm.provider = provider.into();
            cfg.llm.base_url = base_url.into();
            cfg.llm.api_key_env = "HERON_TEST_NO_SUCH_KEY".into();
            model_notice(&cfg)
        };
        assert_eq!(notice("claude-cli", "https://openrouter.ai/api/v1"), None, "it signs in through its own command");
        assert_eq!(notice("http", "http://[::1]:11434/v1"), None, "a model on this computer needs none");
        for far in ["https://openrouter.ai/api/v1", "https://localhost.example.com/v1"] {
            assert!(notice("http", far).is_some_and(|n| n.contains("HERON_TEST_NO_SUCH_KEY")), "{far}");
        }
        assert!(notice("http", "demo").is_some_and(|n| n.starts_with("Demo mode")));
    }

    #[test]
    fn contradictory_eval_modes_and_chat_targets_fail_before_any_work() {
        let modes: &[&[&str]] = &[&["--neural"], &["--spec", "spec.json"], &["--diff", "before.json", "after.json"], &["--calibrate", "labels.json"]];
        for (i, mode) in modes.iter().enumerate() {
            let one = ["heron", "eval"].into_iter().chain(mode.iter().copied());
            assert!(Cli::try_parse_from(one.clone()).is_ok());
            for other in &modes[i + 1..] {
                let both = one.clone().chain(other.iter().copied());
                assert!(matches!(Cli::try_parse_from(both), Err(error) if error.kind() == clap::error::ErrorKind::ArgumentConflict));
            }
        }
        assert!(Cli::try_parse_from(["heron", "chat", "--session", "work"]).is_ok());
        assert!(Cli::try_parse_from(["heron", "chat", "--continue"]).is_ok());
        assert!(matches!(Cli::try_parse_from(["heron", "chat", "--continue", "--session", "work"]), Err(error) if error.kind() == clap::error::ErrorKind::ArgumentConflict));
    }

    #[test]
    fn the_app_never_takes_the_disk_or_the_home_folder_as_its_working_folder() {
        let mut cfg = Config::default();
        let own = cfg.app_workspace();
        let home = dirs::home_dir().unwrap();
        assert!(own.starts_with(&home) && own != home, "{}", own.display());
        // Opened from Finder or started by launchd, with no folder chosen yet.
        for broad in [PathBuf::from("/"), home.clone(), home.parent().unwrap().to_path_buf()] {
            assert_eq!(default_workspace(true, &cfg, broad.clone()), own, "{}", broad.display());
        }
        // Started in a project folder: that folder, as before.
        let project = tempfile::tempdir().unwrap();
        assert_eq!(default_workspace(true, &cfg, project.path().to_path_buf()), project.path());
        // A folder chosen in Settings wins wherever the app started.
        cfg.agent.workspace = project.path().display().to_string();
        assert_eq!(default_workspace(true, &cfg, PathBuf::from("/")), project.path());
        // `heron chat` and `heron run` work where they are started.
        assert_eq!(default_workspace(false, &cfg, home.clone()), home);
    }
    use heron::store::Store;

    #[test]
    fn heron_restore_leaves_permissions_as_they_are() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.ensure_home().unwrap();
        // A copy made while `shell:git *` was an "always" answer, with no "never".
        let copy = {
            let old = Store::open(&dir.path().join("old.db")).unwrap();
            old.create_session("old", "user").unwrap();
            old.kv_set("allow_rules", r#"["shell:git *"]"#).unwrap();
            old.backup(Some(&dir.path().join("old-copy.db"))).unwrap()
        };
        // Now: a "never" only heron.db holds, and no "always".
        {
            let live = Store::open(&cfg.db_path()).unwrap();
            live.create_session("now", "user").unwrap();
            live.kv_set("deny_rules", r#"["web_fetch:*"]"#).unwrap();
        }

        restore(&cfg, &copy).unwrap();
        let store = Store::open(&cfg.db_path()).unwrap();
        assert!(store.list_sessions(10, true).unwrap().iter().any(|s| s.title == "old"), "the copy's data came back");
        assert_eq!(store.kv_get("deny_rules").as_deref(), Some(r#"["web_fetch:*"]"#));
        assert_eq!(store.kv_get("allow_rules").as_deref(), Some("[]"));
        drop(store);

        // When the current database cannot be read, nothing is restored.
        std::fs::write(cfg.db_path(), "not a database").unwrap();
        assert!(format!("{:#}", restore(&cfg, &copy).unwrap_err()).contains("nothing was restored"));
        assert_eq!(std::fs::read_to_string(cfg.db_path()).unwrap(), "not a database");
    }

    #[tokio::test]
    async fn heron_doctor_fails_on_an_incomplete_never_rebuild() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = Config { home: dir.path().join("home"), ..Default::default() };
        cfg.llm.base_url = "demo".into();
        cfg.agent.browser = "off".into();
        cfg.ensure_home().unwrap();
        // Damaged, with no config.toml and no good copy to rebuild from.
        Store::open(&cfg.db_path()).unwrap().kv_set("deny_rules", "{damaged").unwrap();
        let (passed, line) = never_check(&cfg, &Store::open(&cfg.db_path()).unwrap());
        assert!(!passed && line.contains("config.toml is missing") && line.contains("deny_rules_damaged"), "{line}");

        Store::open(&cfg.db_path()).unwrap().kv_set("deny_rules", "{damaged again").unwrap();
        let said = format!("{:#}", doctor(&cfg).await.expect_err("an incomplete rebuild fails `heron doctor`"));
        assert!(said.contains("never"), "{said}");
        // Kept after the first damaged value, not over it (35m).
        assert_eq!(Store::open(&cfg.db_path()).unwrap().kv_get("deny_rules_damaged").as_deref(), Some("{damaged\n{damaged again"));
        // The rules in force are sound again. The leftover damaged value is reported and names
        // the command that clears it, and doctor does not fail just because that junk is kept.
        doctor(&cfg).await.expect("leftover deny_rules_damaged does not fail doctor once the rules are sound");
        let (passed, line) = never_check(&cfg, &Store::open(&cfg.db_path()).unwrap());
        assert!(passed && line.contains("{damaged again") && line.contains("--clear-damaged-nevers") && line.contains("may have been lost"), "{line}");
        // A later rebuild from every source does not hide it either.
        let store = Store::open(&cfg.db_path()).unwrap();
        let mut saved = Config { home: cfg.home.clone(), ..Default::default() };
        saved.permissions.deny = vec!["shell:*sudo*".into()];
        saved.save().unwrap();
        store.kv_set("deny_rules", "{damaged once more").unwrap();
        let (passed, line) = never_check(&cfg, &store);
        assert!(passed && line.contains("rebuilt from config.toml and the last good copy") && line.contains("may have been lost") && line.contains("{damaged again") && line.contains("--clear-damaged-nevers"), "{line}");
        // Cleared with the command the line names, as typed.
        let typed = Cli::try_parse_from(["heron", "doctor", "--clear-damaged-nevers"]).unwrap().command.unwrap();
        assert!(matches!(typed, Cmd::Doctor { clear_damaged_nevers: true }));
        run_standalone(&cfg, &typed).await.unwrap().unwrap();
        doctor(&cfg).await.unwrap();
        assert!(never_check(&cfg, &Store::open(&cfg.db_path()).unwrap()).0);
        assert!(matches!(Cli::try_parse_from(["heron", "doctor"]).unwrap().command, Some(Cmd::Doctor { clear_damaged_nevers: false })));

        // A damaged value that is empty text is kept, and shown, too.
        std::fs::remove_file(cfg.home.join("config.toml")).unwrap();
        store.kv_set("deny_rules", "").unwrap();
        store.kv_set("deny_rules_last_good", "{gone").unwrap();
        let (passed, line) = never_check(&cfg, &store);
        assert!(!passed && line.contains("may have been lost") && line.contains(r#"`deny_rules_damaged`: """#), "{line}");
        doctor(&cfg).await.expect("once the rules are rebuilt, a kept empty damaged value does not fail doctor");
        let (passed, line) = never_check(&cfg, &Store::open(&cfg.db_path()).unwrap());
        assert!(passed && line.contains("--clear-damaged-nevers") && line.contains(r#"`deny_rules_damaged`: """#), "{line}");
    }

    /// A doctor's home: demo model, no browser.
    fn doctor_home(dir: &std::path::Path) -> Config {
        let mut cfg = Config { home: dir.join("home"), ..Default::default() };
        cfg.llm.base_url = "demo".into();
        cfg.agent.browser = "off".into();
        cfg.ensure_home().unwrap();
        cfg
    }

    #[tokio::test]
    async fn doctor_fails_on_an_unreadable_database() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = doctor_home(dir.path());
        Store::open(&cfg.db_path()).unwrap().create_session("now", "user").unwrap();
        doctor(&cfg).await.unwrap();

        // Garbage where heron.db was: it fails, through the command as typed.
        std::fs::write(cfg.db_path(), "this is not a database").unwrap();
        let said = format!("{:#}", run_standalone(&cfg, &Cmd::Doctor { clear_damaged_nevers: false }).await.unwrap().expect_err("an unreadable database fails `heron doctor`"));
        assert!(said.contains("database"), "{said}");
    }

    #[test]
    fn the_link_names_the_port_that_was_opened() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = doctor_home(dir.path());
        cfg.server.port = 7777;
        assert_eq!(linked_port(&cfg), 7777);
        Store::open(&cfg.db_path()).unwrap().kv_set(SERVER_PORT, "18888").unwrap();
        assert_eq!(linked_port(&cfg), 18888);
    }

    #[tokio::test]
    async fn doctor_fails_when_the_model_does_not_answer() {
        let dir = tempfile::tempdir().unwrap();
        let mut cfg = doctor_home(dir.path());
        let port = std::net::TcpListener::bind("127.0.0.1:0").unwrap().local_addr().unwrap().port();
        cfg.llm.base_url = format!("http://127.0.0.1:{port}/v1");
        cfg.llm.provider = "http".into();
        let said = format!("{:#}", doctor(&cfg).await.expect_err("fails"));
        assert!(said.contains("model"), "{said}");
    }

    /// The "never" rules are damaged and cannot be rebuilt (config.toml cannot be parsed): the never
    /// line fails, and so does `heron doctor`.
    #[tokio::test]
    async fn doctor_fails_when_the_nevers_cannot_be_rebuilt() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = doctor_home(dir.path());
        Store::open(&cfg.db_path()).unwrap().kv_set("deny_rules", "{damaged").unwrap();
        std::fs::write(cfg.home.join("config.toml"), "[permissions\n").unwrap();
        let (passed, line) = never_check(&cfg, &Store::open(&cfg.db_path()).unwrap());
        assert!(!passed && line.contains("config.toml"), "{line}");
        let said = format!("{:#}", doctor(&cfg).await.expect_err("fails"));
        assert!(said.contains("never"), "{said}");
    }

    /// The kept damaged value can't be read (here: a blob where text should be) while the saved rules
    /// are sound: the never line must fail, not pass unnoticed, and so must `heron doctor`.
    #[tokio::test]
    async fn doctor_fails_when_the_damaged_record_cannot_be_read() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = doctor_home(dir.path());
        Store::open(&cfg.db_path()).unwrap().kv_set("deny_rules", r#"["web_fetch:*"]"#).unwrap();
        // Control: with nothing kept, the line passes and so does the command.
        let (passed, line) = never_check(&cfg, &Store::open(&cfg.db_path()).unwrap());
        assert!(passed, "{line}");
        doctor(&cfg).await.unwrap();

        heron::test_isolation::open_connection(cfg.db_path()).unwrap().execute("INSERT INTO kv(k, v) VALUES ('deny_rules_damaged', X'00ff')", []).unwrap();
        let store = Store::open(&cfg.db_path()).unwrap();
        assert!(heron::app::kept_damaged_nevers(&store).is_err(), "the setup no longer makes the kept value unreadable");
        let (passed, line) = never_check(&cfg, &store);
        assert!(!passed && !line.is_empty(), "an unreadable damaged record passed the never check: {line}");
        let said = format!("{:#}", doctor(&cfg).await.expect_err("an unreadable damaged record fails `heron doctor`"));
        assert!(said.contains("never"), "{said}");
    }

    /// `heron restore` as typed goes through `restore_keeping_nevers`, not a bare copy.
    #[tokio::test]
    async fn the_restore_command_leaves_permissions_as_they_are() {
        let dir = tempfile::tempdir().unwrap();
        let cfg = doctor_home(dir.path());
        let copy = {
            let old = Store::open(&dir.path().join("old.db")).unwrap();
            old.create_session("old", "user").unwrap();
            old.kv_set("allow_rules", r#"["shell:git *"]"#).unwrap();
            old.backup(Some(&dir.path().join("old-copy.db"))).unwrap()
        };
        {
            let live = Store::open(&cfg.db_path()).unwrap();
            live.create_session("now", "user").unwrap();
            live.kv_set("deny_rules", r#"["web_fetch:*"]"#).unwrap();
        }
        run_standalone(&cfg, &Cmd::Restore { file: copy }).await.unwrap().unwrap();
        let store = Store::open(&cfg.db_path()).unwrap();
        assert!(store.list_sessions(10, true).unwrap().iter().any(|s| s.title == "old"), "the copy's data came back");
        assert_eq!(store.kv_get("deny_rules").as_deref(), Some(r#"["web_fetch:*"]"#));
        assert_eq!(store.kv_get("allow_rules").as_deref(), Some("[]"));
    }

    #[test]
    fn only_a_broken_pipe_exits_quietly() {
        // A reader closing early (`heron audit | head`) leaves quietly.
        assert!(is_broken_pipe_print(
            "failed printing to stdout: Broken pipe (os error 32)"
        ));
        assert!(is_broken_pipe_print(
            "failed printing to stderr: Broken pipe (os error 32)"
        ));
        // Windows broken-pipe errors are worded differently.
        assert!(is_broken_pipe_print(
            "failed printing to stdout: The pipe has been ended. (os error 109)"
        ));
        assert!(is_broken_pipe_print(
            "failed printing to stdout: The pipe is being closed. (os error 232)"
        ));
        // Any other output failure must still fail loudly: a full disk must not
        // be mistaken for a successful export.
        assert!(!is_broken_pipe_print(
            "failed printing to stdout: No space left on device (os error 28)"
        ));
        assert!(!is_broken_pipe_print(
            "failed printing to stderr: No space left on device (os error 28)"
        ));
        assert!(!is_broken_pipe_print(
            "failed printing to stdout: Input/output error (os error 5)"
        ));
        assert!(!is_broken_pipe_print("something else entirely"));
    }

    #[test]
    fn providers_shows_the_hint_when_probes_are_refused() {
        let st = |installed: bool, logged_in: Option<bool>| heron::cli_llm::ProviderStatus {
            id: "codex-cli".into(),
            display_name: "Codex".into(),
            installed,
            version: None,
            logged_in,
            plan: None,
            hint: "the sandbox is off, so Heron won't run Codex".into(),
        };
        // Installed with no login probed: the refusal is the only reason to print the hint.
        assert!(shows_provider_hint(&st(true, None), true));
        assert!(!shows_provider_hint(&st(true, None), false));
        assert!(!shows_provider_hint(&st(true, Some(true)), false));
        assert!(shows_provider_hint(&st(false, None), false) && shows_provider_hint(&st(true, Some(false)), false));
        // Refused exactly when probe_status refuses: on macOS with the sandbox off.
        let mut off = Config::default();
        off.agent.sandbox = "off".into();
        assert_eq!(probes_refused(&off), cfg!(target_os = "macos"));
    }
}

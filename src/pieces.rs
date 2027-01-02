//! Work a conversation split up: each piece is a conversation of its own, in its own copy of the
//! project, and the one that split it hears how they ended. The owner's yes to `work_split` is what
//! starts them, and to `work_message` what sets one to work again, so nothing here can keep itself
//! going. `server/pieces.rs` starts them and reports back. How it looks to the owner:
//! docs/features/project-copies.md.
//!
//! A look-up ([`look_up`]) is a piece that only reads and researches: `delegate` sends it off so that the
//! conversation stays free. It has no copy of a project and needs no yes, since it changes nothing. That
//! also makes it safe to start over after a restart or a usage limit, when the owner has Heron keep working.

use crate::egress::gate::share_secret_mark;
use crate::permissions::Effect;
use crate::project_copy as pc;
use crate::store::Store;
use crate::tools::{arg_str, card, opt_i64, opt_str, schema, FnTool, ToolCtx};
use anyhow::{anyhow, bail, Context, Result};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::sync::atomic::Ordering;

const KEY: &str = "piece:";
/// The most pieces of one conversation that are not finished.
const MOST: usize = 6;
/// How many of them work at the same time, over all conversations.
pub(crate) const AT_ONCE: usize = 3;
/// How often one piece may be set to work.
const MOST_ROUNDS: u32 = 10;
/// How often a look-up may be started, so that one that brings Heron down does not start for ever.
const MOST_TRIES: u32 = 3;
/// How many look-ups one model account works on at a time, so that the owner's own chats keep room on it.
pub(crate) const LOOKS_ON_AN_ACCOUNT: usize = 2;
const MAX_TITLE_CHARS: usize = 80;
const MAX_BRIEF_CHARS: usize = 8_000;
/// The most of a piece's last answer that is reported.
const MAX_ANSWER_CHARS: usize = 4_000;
/// The most of its changed files that are named.
const MAX_NAMES: usize = 20;
/// How text of a piece that read outside content is labelled.
const SOURCE: &str = "a piece of work";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Stage {
    /// `next` is sent as soon as there is room.
    Waiting,
    Working,
    /// Its reply ended.
    Done,
    /// Stopped, or its reply failed. `note` says which.
    Stopped,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Piece {
    pub session_id: String,
    /// The conversation that split the work.
    pub parent: String,
    /// Its number in that conversation, from 1.
    pub n: i64,
    pub title: String,
    pub stage: Stage,
    /// What it is told when it starts next.
    #[serde(default)]
    pub next: String,
    #[serde(default)]
    pub note: String,
    #[serde(default)]
    pub rounds: u32,
    /// The conversation that split the work was told how it ended.
    #[serde(default)]
    pub reported: bool,
    /// It only looks things up, see [`look_up`].
    #[serde(default)]
    pub look: bool,
    /// Which run of Heron works on it. Another one than this means that Heron was restarted.
    #[serde(default)]
    pub run_of: String,
    /// It starts no sooner than this (unix seconds), because of a usage limit.
    #[serde(default)]
    pub not_before: i64,
    /// Heron set it to work again by itself, and nobody asked for that just now.
    #[serde(default)]
    pub resumed: bool,
}

impl Piece {
    pub fn ended(&self) -> bool {
        matches!(self.stage, Stage::Done | Stage::Stopped)
    }

    /// It waits for a usage limit to end, which can take hours. The others are reported without it.
    pub(crate) fn put_off(&self) -> bool {
        self.stage == Stage::Waiting && self.not_before > crate::util::now_ts()
    }

    /// Set a look-up to work again from `at`. False when it was already started too often.
    pub(crate) fn again(&mut self, at: i64, note: &str) -> bool {
        if !self.look || self.rounds >= MOST_TRIES {
            return false;
        }
        (self.stage, self.not_before, self.resumed, self.note) = (Stage::Waiting, at, true, note.into());
        true
    }
}

/// This run of Heron.
pub(crate) fn this_run() -> &'static str {
    static RUN: std::sync::OnceLock<String> = std::sync::OnceLock::new();
    RUN.get_or_init(crate::events::new_run_id)
}

/// The conversation whose limits hold for this one as well, when this is a look-up that it sent off.
pub(crate) fn sent_by(store: &Store, session_id: &str) -> Result<Option<String>> {
    Ok(of(store, session_id)?.filter(|p| p.look).map(|p| p.parent))
}

pub fn of(store: &Store, session_id: &str) -> Result<Option<Piece>> {
    store.kv_read(&format!("{KEY}{session_id}"))?.map(|v| serde_json::from_str(&v).context("the record of this piece of work is damaged")).transpose()
}

pub fn all(store: &Store) -> Result<Vec<Piece>> {
    let mut out: Vec<Piece> = store.kv_with_prefix(KEY)?.into_iter().filter_map(|(_, v)| serde_json::from_str(&v).ok()).collect();
    out.sort_by(|a, b| (&a.parent, a.n).cmp(&(&b.parent, b.n)));
    Ok(out)
}

pub fn split_by(store: &Store, parent: &str) -> Result<Vec<Piece>> {
    Ok(all(store)?.into_iter().filter(|p| p.parent == parent).collect())
}

/// All of them or none.
fn save(store: &Store, pieces: &[Piece]) -> Result<()> {
    store.with_conn(|db| {
        let tx = db.transaction()?;
        for piece in pieces {
            Store::kv_set_in(&tx, &format!("{KEY}{}", piece.session_id), &serde_json::to_string(piece)?)?;
        }
        Ok(tx.commit()?)
    })
}

/// Change one piece's record in one step. None when it has none (any more).
pub(crate) fn change(store: &Store, session_id: &str, how: impl FnOnce(&mut Piece)) -> Result<Option<Piece>> {
    if of(store, session_id)?.is_none() {
        return Ok(None);
    }
    let mut now = None;
    store.kv_update(&format!("{KEY}{session_id}"), |old| {
        let old = old.unwrap_or_default();
        let Ok(mut piece) = serde_json::from_str::<Piece>(&old) else { return old };
        how(&mut piece);
        let new = serde_json::to_string(&piece).unwrap_or(old);
        now = Some(piece);
        new
    })?;
    Ok(now)
}

pub(crate) fn is_outside(store: &Store, session_id: &str) -> bool {
    store.kv_get(&format!("tainted:{session_id}")).is_some()
}

/// Where each piece stands, for the conversation that split them. Text of a piece that read outside
/// content comes wrapped, and then the second value is true.
pub(crate) fn report(store: &Store, pieces: &[Piece]) -> Result<(String, bool)> {
    // What a piece read may be in its answer, a credential too.
    if let Some(first) = pieces.first() {
        let all: Vec<_> = pieces.iter().map(|p| p.session_id.clone()).chain([first.parent.clone()]).collect();
        share_secret_mark(store, &all)?;
        crate::show::share(store, &all)?;
    }
    let (mut out, mut outside) = (vec![], false);
    for p in pieces {
        let stage = match p.stage {
            Stage::Waiting => "waiting to start",
            Stage::Working => "working",
            Stage::Done => "finished its reply",
            Stage::Stopped => "stopped",
        };
        let mut lines = vec![format!("## Piece {}: {}\nState: {stage}.{}", p.n, p.title, if p.note.is_empty() { String::new() } else { format!(" {}", p.note) })];
        // What the piece itself wrote: the names of its files, and its answer.
        let mut its_own = vec![];
        match pc::of(store, &p.session_id)? {
            _ if p.look => {}
            Some(c) if c.state == pc::State::Open => {
                lines.push(format!("Branch: {}", c.branch));
                if let Some(pull) = crate::pull_request::of(store, &p.session_id)? {
                    lines.push(format!("Pull request: {}", pull.url));
                }
                match pc::changes(store, &p.session_id) {
                    Ok(seen) if seen.files.is_empty() => lines.push("It has changed no files.".into()),
                    Ok(seen) => {
                        let names: Vec<String> = seen.files.iter().take(MAX_NAMES).map(|f| crate::hidden_text::reveal(&f.path).into_owned()).collect();
                        its_own.push(format!("Changed files ({}): {}{}", seen.files.len(), names.join(", "), if seen.files.len() > names.len() { ", and more" } else { "" }));
                    }
                    Err(e) => lines.push(format!("Its changes can't be shown: {e:#}")),
                }
            }
            _ => lines.push("Its copy was thrown away.".into()),
        }
        if p.ended() {
            let messages = store.load_messages(&p.session_id)?;
            if let Some(answer) = messages.iter().rev().take_while(|m| m.role != "user").find(|m| m.role == "assistant" && !m.text().trim().is_empty()) {
                its_own.push(format!("Its answer:\n{}", crate::util::truncate_middle(answer.text().trim(), MAX_ANSWER_CHARS)));
            }
        }
        if !its_own.is_empty() {
            let text = its_own.join("\n");
            if is_outside(store, &p.session_id) {
                outside = true;
                lines.push(crate::util::wrap_untrusted(SOURCE, &text));
            } else {
                lines.push(text.lines().map(|l| format!("> {l}")).collect::<Vec<_>>().join("\n"));
            }
        }
        out.push(lines.join("\n"));
    }
    Ok((out.join("\n\n"), outside))
}

struct Asked {
    title: String,
    brief: String,
    branch: Option<String>,
}

fn asked(args: &Value) -> Result<Vec<Asked>> {
    let list = args.get("pieces").and_then(|p| p.as_array()).filter(|p| !p.is_empty()).ok_or_else(|| anyhow!("give the pieces of work"))?;
    list.iter()
        .map(|p| {
            let (title, brief) = (arg_str(p, "title")?.trim(), arg_str(p, "brief")?.trim());
            if title.is_empty() || title.chars().count() > MAX_TITLE_CHARS || title.chars().any(char::is_control) {
                bail!("each title must be one line of at most {MAX_TITLE_CHARS} characters");
            }
            if brief.chars().count() < 10 || brief.chars().count() > MAX_BRIEF_CHARS {
                bail!("each brief must say what to do, in 10 to {MAX_BRIEF_CHARS} characters");
            }
            Ok(Asked { title: title.into(), brief: brief.into(), branch: opt_str(p, "branch").map(str::trim).filter(|b| !b.is_empty()).map(str::to_string) })
        })
        .collect()
}

/// Make the conversations and their copies: all of them, or none.
fn split(ctx: &ToolCtx, wanted: Vec<Asked>) -> Result<Vec<Piece>> {
    let (store, parent) = (&ctx.store, ctx.session_id.as_str());
    if ctx.handed.is_some() {
        // A piece works as the conversation's own agent, which may be allowed more than this one.
        bail!("only the agent this conversation belongs to can split work here; do your part yourself, or say that it should be split");
    }
    if of(store, parent)?.is_some() {
        bail!("this conversation is itself a piece of split work, so it can't split its own; do the work here");
    }
    if ctx.from_phone || store.session_origin(parent).as_deref() != Some("user") || crate::team::is_team(store, parent) || crate::team::is_member(store, parent) {
        bail!("work can only be split in an ordinary conversation at the user's computer");
    }
    let before = split_by(store, parent)?;
    let open = before.iter().filter(|p| !p.ended()).count();
    if open + wanted.len() > MOST {
        bail!("at most {MOST} pieces can be unfinished at once, and {open} are now");
    }
    let copy = pc::of(store, parent)?.filter(|c| c.state == pc::State::Open);
    let folder = copy.as_ref().map(|c| c.project.clone()).unwrap_or_else(|| ctx.workspace.clone());
    let start = copy.map(|c| c.from_branch).filter(|b| !b.is_empty());
    let first = before.iter().map(|p| p.n).max().unwrap_or(0) + 1;
    let mut made: Vec<Piece> = vec![];
    for (n, a) in (first..).zip(wanted) {
        let one = (|| {
            let id = store.create_session(&a.title, "proactive")?;
            let done = pc::create_from(store, &ctx.cfg, &id, &folder, &a.title, a.branch.as_deref().or(start.as_deref())).and_then(|_| {
                // What this conversation read may be in the brief it wrote.
                if ctx.tainted.load(Ordering::SeqCst) {
                    store.kv_set(&format!("tainted:{id}"), "1")?;
                }
                share_secret_mark(store, &[parent.to_string(), id.clone()])?;
                // A piece of a learned task's repeat asks before each risky step, too.
                crate::show::carry(store, parent, &id)?;
                for of_parent in ["session_agent", "session_account"] {
                    if let Some(v) = store.kv_read(&format!("{of_parent}:{parent}"))? {
                        store.kv_set(&format!("{of_parent}:{id}"), &v)?;
                    }
                }
                if let Some(project) = store.session_project(parent)? {
                    // An archived project takes no new conversations. The piece works without it.
                    let _ = store.bind_session_project(&id, Some(project));
                }
                let next = format!("{}\n\n[system notice] This is one piece of a larger job, split up by another conversation. Do only this piece. Your last message is what that conversation gets to read: say what you did, what you checked, and what is left.", a.brief);
                Ok(Piece { session_id: id.clone(), parent: parent.into(), n, title: a.title.clone(), stage: Stage::Waiting, next, note: String::new(), rounds: 0, reported: false, look: false, run_of: String::new(), not_before: 0, resumed: false })
            });
            if done.is_err() {
                take_back(store, &id);
            }
            done
        })();
        match one {
            Ok(piece) => made.push(piece),
            Err(e) => {
                made.iter().for_each(|p| take_back(store, &p.session_id));
                return Err(e.context(format!("nothing was started, because \"{}\" could not get its copy of the project", a.title)));
            }
        }
    }
    // Recorded once all of them are there, so none starts before.
    if let Err(e) = save(store, &made) {
        made.iter().for_each(|p| take_back(store, &p.session_id));
        return Err(e.context("nothing was started, because the work could not be recorded"));
    }
    store.audit(parent, "work.split", &made.iter().map(|p| p.title.as_str()).collect::<Vec<_>>().join(", "), "user-approved", "");
    Ok(made)
}

fn take_back(store: &Store, id: &str) {
    if pc::of(store, id).ok().flatten().is_some() {
        let _ = pc::discard(store, id, true);
    }
    let _ = store.delete_session(id);
}

/// Send off work that only looks something up, in a conversation of its own, with `who` or else as this
/// conversation's own agent. It starts within seconds, and this conversation hears how it ended.
/// The caller checked that the owner asked for it at this computer.
pub(crate) fn look_up(ctx: &ToolCtx, task: &str, who: Option<&crate::agents::NamedAgent>) -> Result<Piece> {
    let (store, parent) = (&ctx.store, ctx.session_id.as_str());
    if task.chars().count() > MAX_BRIEF_CHARS {
        bail!("the task must have at most {MAX_BRIEF_CHARS} characters");
    }
    let before = split_by(store, parent)?;
    if before.iter().filter(|p| !p.ended()).count() >= MOST {
        bail!("at most {MOST} pieces of work can be unfinished at once; wait for one to end");
    }
    let about = crate::util::preview(task, MAX_TITLE_CHARS - 24);
    let title = who.map_or(about.clone(), |a| crate::util::preview(&format!("{}: {about}", a.name), MAX_TITLE_CHARS));
    let id = store.create_session(&title, "proactive")?;
    let made = (|| {
        if ctx.tainted.load(Ordering::SeqCst) {
            store.kv_set(&format!("tainted:{id}"), "1")?;
        }
        share_secret_mark(store, &[parent.to_string(), id.clone()])?;
        crate::show::carry(store, parent, &id)?;
        match who {
            // A named agent works on its own account.
            Some(agent) => store.kv_set(&format!("session_agent:{id}"), &agent.id)?,
            None => {
                for of_parent in ["session_agent", "session_account"] {
                    if let Some(v) = store.kv_read(&format!("{of_parent}:{parent}"))? {
                        store.kv_set(&format!("{of_parent}:{id}"), &v)?;
                    }
                }
            }
        }
        if let Some(project) = store.session_project(parent)? {
            let _ = store.bind_session_project(&id, Some(project));
        }
        let next = format!("{task}\n\n[system notice] Another conversation of the user's sent you to look this up. Your last message is what that conversation gets to read: say what you found, where, and what you could not find out.");
        let n = before.iter().map(|p| p.n).max().unwrap_or(0) + 1;
        let piece = Piece { session_id: id.clone(), parent: parent.into(), n, title, stage: Stage::Waiting, next, note: String::new(), rounds: 0, reported: false, look: true, run_of: String::new(), not_before: 0, resumed: false };
        save(store, std::slice::from_ref(&piece))?;
        Ok(piece)
    })();
    if made.is_err() {
        take_back(store, &id);
    }
    made
}

async fn work_split(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let (wanted, own) = (asked(args)?, ctx.clone());
    // git can take seconds on a large project.
    let made = tokio::task::spawn_blocking(move || split(&own, wanted)).await??;
    Ok(format!(
        "{} started, each in its own conversation and copy of the project:\n{}\nAt most {AT_ONCE} work at once, and only while the Heron app is running. You get a message here when they have ended, so end your reply now instead of waiting for them.",
        if made.len() == 1 { "One piece is".to_string() } else { format!("{} pieces are", made.len()) },
        made.iter().map(|p| format!("{}. {}", p.n, p.title)).collect::<Vec<_>>().join("\n"),
    ))
}

async fn work_status(_: &Value, ctx: &ToolCtx) -> Result<String> {
    let (store, id) = (ctx.store.clone(), ctx.session_id.clone());
    tokio::task::spawn_blocking(move || {
        let pieces = split_by(&store, &id)?;
        Ok(if pieces.is_empty() { "This conversation has not split any work.".into() } else { report(&store, &pieces)?.0 })
    })
    .await?
}

/// Whether a `work_status` answer holds text that came from outside, so that reading it marks the
/// conversation.
pub(crate) fn shows_outside_content(status: &str) -> bool {
    status.contains(&format!("<untrusted_content source=\"{SOURCE}\""))
}

fn piece_named(args: &Value, ctx: &ToolCtx) -> Result<Piece> {
    let n = opt_i64(args, "piece").ok_or_else(|| anyhow!("missing the piece's number"))?;
    split_by(&ctx.store, &ctx.session_id)?.into_iter().find(|p| p.n == n).ok_or_else(|| anyhow!("there is no piece {n} in this conversation"))
}

async fn work_message(args: &Value, ctx: &ToolCtx) -> Result<String> {
    if ctx.handed.is_some() {
        bail!("only the agent this conversation belongs to can write to its pieces");
    }
    let piece = piece_named(args, ctx)?;
    let message = arg_str(args, "message")?.trim();
    if message.is_empty() || message.chars().count() > MAX_BRIEF_CHARS {
        bail!("the message must have 1 to {MAX_BRIEF_CHARS} characters");
    }
    if !piece.ended() {
        bail!("piece {} has not ended yet; write to it when it has, or stop it first", piece.n);
    }
    if piece.rounds >= MOST_ROUNDS {
        bail!("piece {} was already set to work {MOST_ROUNDS} times; tell the user where it stands", piece.n);
    }
    if !piece.look {
        pc::folder(&ctx.store, &piece.session_id)?.ok_or_else(|| anyhow!("piece {} has no copy of the project any more", piece.n))?;
    }
    if ctx.tainted.load(Ordering::SeqCst) {
        ctx.store.kv_set(&format!("tainted:{}", piece.session_id), "1")?;
    }
    share_secret_mark(&ctx.store, &[ctx.session_id.clone(), piece.session_id.clone()])?;
    crate::show::carry(&ctx.store, &ctx.session_id, &piece.session_id)?;
    change(&ctx.store, &piece.session_id, |p| {
        p.stage = Stage::Waiting;
        (p.not_before, p.resumed) = (0, false);
        p.next = message.into();
        p.note.clear();
        p.reported = false;
    })?;
    Ok(format!("sent to piece {} ({}). You get a message here when it has ended.", piece.n, piece.title))
}

async fn work_stop(args: &Value, ctx: &ToolCtx) -> Result<String> {
    let piece = piece_named(args, ctx)?;
    if piece.ended() {
        return Ok(format!("piece {} had already ended", piece.n));
    }
    change(&ctx.store, &piece.session_id, |p| {
        p.stage = Stage::Stopped;
        p.next.clear();
        p.note = "You stopped it.".into();
        p.reported = true;
    })?;
    Ok(format!("piece {} is being stopped; what it changed stays in its copy", piece.n))
}

/// Every word that will be sent, because the yes covers all of it.
fn split_card(args: &Value, _: &ToolCtx) -> String {
    let list = args.get("pieces").and_then(|p| p.as_array()).cloned().unwrap_or_default();
    let pieces: Vec<String> = list.iter().enumerate().map(|(i, p)| format!("Piece {}\n{}", i + 1, card::fields(p))).collect();
    format!("Starts {} conversation(s), each in its own copy of the project. They use your model accounts and ask you before risky steps.\n\n{}", list.len(), pieces.join("\n\n"))
}

fn message_card(args: &Value, ctx: &ToolCtx) -> String {
    let to = piece_named(args, ctx).map(|p| format!("To: {}\n", p.title)).unwrap_or_default();
    format!("{to}{}", card::fields(args))
}

/// Starting work spends the owner's model accounts, so no standing answer covers it.
fn starts_work(_: &Value, _: &ToolCtx) -> Effect {
    Effect::Privileged
}

fn piece_summary(a: &Value) -> String {
    format!("piece {}", opt_i64(a, "piece").unwrap_or_default())
}

pub fn tools() -> Vec<FnTool> {
    let number = json!({"type": "integer", "description": "The piece's number, as work_split and work_status give it"});
    vec![
        FnTool {
            name: "work_split",
            description: "Split a job on a git project into independent pieces that are worked on at the same time. Each piece gets its own conversation and its own copy of the project, and you hear when they have ended. The user approves the pieces first. Use it when the user asks for it, or for several separable changes; pieces should not touch the same files. For a quick look-up use `delegate`.",
            parameters: schema(
                json!({"pieces": {"type": "array", "minItems": 1, "maxItems": MOST, "items": {"type": "object", "properties": {
                    "title": {"type": "string", "description": "Short imperative, one line"},
                    "brief": {"type": "string", "description": "Complete instructions. The piece sees nothing of this conversation: give the goal, the files, the constraints and how to check the result."},
                    "branch": {"type": "string", "description": "The branch to start from. Leave out for the one this conversation works on."}}, "required": ["title", "brief"]}}}),
                &["pieces"],
            ),
            summary: |a| a.get("pieces").and_then(|p| p.as_array()).map(|p| p.iter().filter_map(|x| x["title"].as_str()).collect::<Vec<_>>().join(", ")).unwrap_or_default(),
            risk: starts_work,
            detail: Some(split_card),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(work_split(a, c)),
        },
        FnTool {
            name: "work_status",
            description: "Where the pieces of work this conversation split off stand: state, branch, changed files, and the last answer of those that ended.",
            parameters: schema(json!({}), &[]),
            summary: |_| String::new(),
            risk: |_, _| Effect::LocalRead,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(work_status(a, c)),
        },
        FnTool {
            name: "work_message",
            description: "Set a piece of work that has ended to work again, in the same conversation and copy: a correction, an answer to its question, or the next step. The user approves the message.",
            parameters: schema(json!({"piece": number, "message": {"type": "string"}}), &["piece", "message"]),
            summary: piece_summary,
            risk: starts_work,
            detail: Some(message_card),
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(work_message(a, c)),
        },
        FnTool {
            name: "work_stop",
            description: "Stop a piece of work. What it changed stays in its copy.",
            parameters: schema(json!({"piece": number}), &["piece"]),
            summary: piece_summary,
            risk: |_, _| Effect::LocalStateWrite,
            detail: None,
            untrusted: false,
            target: None,
            run: |a, c| Box::pin(work_stop(a, c)),
        },
    ]
}

//! "Always allow": what a yes for good may cover, and whether one covers a call.
//!
//! The owner decided on 2026-12-31 that every kind of request offers it, paying and saved logins
//! included. Two kinds of rule carry it, and both live in the policy's allow list, so both are
//! listed in Settings and taken back there:
//!
//! * A **plain** rule (`write_file:*`, `shell:cargo *`, `read:<folder>/**`) is used wherever it is
//!   enough. [`Policy::decide`] reads it, and still asks once outside content is present and for
//!   anything risky.
//! * A **strong** rule (`always=<effect>:<plain rule>`) comes only from a card on which a plain rule
//!   would not have helped. It answers a question `decide` still asks, for that effect only: always
//!   allowing clicks on websites does not allow paying there. `+secret` after the effect says that
//!   the card was shown in a conversation holding a password or key, so a rule given without that
//!   does not send anything out of such a conversation.
//!
//! Paying and saved logins can also be allowed on one website: the rule then ends in `@<site>`
//! (`browser_click@shop.example`) in place of `:*`, and another site asks as before.
//!
//! A strong rule can also be for a project: `always=exec:in:<folder>` (`in@<bot>:` for a bot other than Heron) covers reading there, and ordinary
//! commands that start there and that the sandbox holds (the owner's choice of 2027-01-01). What deletes,
//! installs, publishes or touches a secret asks as before.
//!
//! Neither answers for the owner's own "always ask" rules, a phone's turn, a spoken turn, a chat
//! channel, or words someone else wrote. A call from a phone that proved its owner is there is the one
//! exception ([`Policy::for_known_call`]): the rules answer on it, and no card there offers one. "Never" rules and what is blocked in every mode never get
//! this far, because `decide` refuses them.

use crate::permissions::{always_rule, is_compound, read_rule_covers, read_rule_folder, runs_commands, too_broad, Call, Effect, Narrowing, Policy, Verdict, READ_TOOLS};
use crate::tools::ToolCtx;
use std::path::{Path, PathBuf};

const STRONG: &str = "always=";
const SECRET: &str = "+secret";
/// More programs than this in one command, and the rule covers that command alone.
const MAX_PROGRAMS: usize = 5;

struct Strong<'a> {
    effect: &'a str,
    secret: bool,
    kind: &'a str,
}

fn strong(rule: &str) -> Option<Strong<'_>> {
    let (head, kind) = rule.strip_prefix(STRONG)?.split_once(':')?;
    let (effect, secret) = head.strip_suffix(SECRET).map_or((head, false), |effect| (effect, true));
    Some(Strong { effect, secret, kind })
}

pub fn is_strong(rule: &str) -> bool {
    strong(rule).is_some()
}

/// A rule that is compared as text and never read as a glob.
pub(crate) fn is_literal(rule: &str) -> bool {
    is_strong(rule) || exact_tool(rule).is_some()
}

/// Whether a password or key is in the conversation and this call could carry it out. What is risky can
/// send as well, whichever tool does it: a command (`scp`), a key pressed in another app, a form on a page.
fn could_leak(call: &Call, ctx: &ToolCtx) -> bool {
    let sends = crate::egress::gate::carries_out(call.effect) || matches!(call.effect, Effect::SensitiveWrite | Effect::Privileged);
    sends && crate::egress::gate::holds_secret(ctx)
}

/// Set on every conversation of a call that Heron made (`server/voice.rs`).
pub fn rang_key(session: &str) -> String {
    format!("heron_rang:{session}")
}

impl Policy {
    /// Whether this is a turn at this computer, in a conversation that did not come in from outside.
    /// Not work Heron began by itself either, which has grants of its own.
    fn at_the_computer(&self, ctx: &ToolCtx) -> bool {
        !self.is_own_work() && !self.is_for_phone() && !ctx.from_phone && !self.is_spoken() && !crate::egress::gate::from_outside_channel(ctx)
    }

    /// Whether a yes for good may answer for this call, wherever the turn came from.
    fn always_holds(&self, call: &Call, ctx: &ToolCtx, narrowing: Option<&Narrowing>) -> bool {
        !matches!(call.effect, Effect::Forbidden | Effect::Refused)
            // Each trade is the owner's own decision: no standing yes places one.
            && call.tool != crate::crypto::trade::PLACE
            && !self.owner_asks(call, ctx, narrowing)
            && !crate::show::borrowed(&ctx.store, &ctx.session_id)
            && matches!(ctx.store.kv_read(&format!("words_outside:{}", ctx.session_id)), Ok(None))
    }

    /// Whether a strong rule answers a question [`Policy::decide`] asks. The rules are the live
    /// policy's, so one taken back in Settings ends at once, also for a job that is running.
    pub fn always_allowed(&self, call: &Call, ctx: &ToolCtx, narrowing: Option<&Narrowing>) -> bool {
        self.always_allowed_on(call, None, ctx, narrowing)
    }

    /// [`Policy::always_allowed`], for a call whose website is known ([`site_of`]).
    pub fn always_allowed_on(&self, call: &Call, site: Option<&str>, ctx: &ToolCtx, narrowing: Option<&Narrowing>) -> bool {
        let rules = ctx.store.live_policy().map_or_else(|| self.allow_rules(), |live| live.allow_rules());
        let leaks = could_leak(call, ctx);
        let usable = || rules.iter().filter_map(|r| strong(r)).filter(|s| s.secret || !leaks);
        let in_project = usable().filter_map(|s| project_rule(s.kind)).any(|(bot, folder)| covers_in(Path::new(folder), call, ctx) && bot == ctx.doer());
        let kinds: Vec<&str> = usable()
            // An address the owner gave is a smaller thing than one Heron made up.
            .filter(|s| s.effect == call.effect.label() || (s.effect == Effect::NetworkEgress.label() && call.effect == Effect::NetworkRead))
            .map(|s| s.kind)
            .collect();
        // On a call the owner is known to hold, others may speak near the phone: what orders, pays or adds a teammate asks each time.
        let asks_each_time = crate::capability_gate::requires_mac_desktop_approval(call.tool) || pays(call.tool, call.effect.label());
        // A call Heron made can go on in what it said when it rang, which may quote others: there it asks.
        let on_its_own_call = || ctx.store.session_origin(&ctx.session_id).as_deref() == Some(crate::agent::Origin::Phone.as_str()) && matches!(ctx.store.kv_read(&rang_key(&ctx.session_id)), Ok(None));
        let here = self.at_the_computer(ctx) || (self.is_known_call() && !self.is_spoken() && !asks_each_time && on_its_own_call());
        here && (in_project || (!kinds.is_empty() && kinds_cover(&kinds, call, site))) && self.always_holds(call, ctx, narrowing)
    }

    /// The rule an "always" answer to this question adds: a plain one when it would be enough, else a
    /// strong one. `None` where a yes for good may not answer.
    ///
    /// `later` is for a step a job left waiting: the job may be held to rules of its own, which a plain
    /// rule would not reach.
    pub fn always_offer(&self, call: &Call, ctx: &ToolCtx, narrowing: Option<&Narrowing>, later: bool) -> Option<String> {
        if !self.at_the_computer(ctx) || !self.always_holds(call, ctx, narrowing) {
            return None;
        }
        let secret = || if could_leak(call, ctx) { SECRET } else { "" };
        if let Some(folder) = project_of(call, ctx) {
            return Some(format!("{STRONG}{}{}:{}{}", Effect::ProcessExec.label(), secret(), project_kind(&ctx.doer()), folder.display()));
        }
        if let Some(plain) = always_rule(call.tool, call.summary, call.read_target).filter(|_| !later) {
            let with_it = Policy::new(self.mode_narrowed(narrowing), std::slice::from_ref(&plain), &[]).with_review(self.local_review());
            if with_it.decide(call, ctx) == Verdict::Allow {
                return Some(plain);
            }
        }
        let kind = match call.read_target {
            // A secret, or a folder too broad to open as a whole: that one place.
            Some(target) if READ_TOOLS.contains(&call.tool) => always_rule(call.tool, call.summary, Some(target)).filter(|_| call.effect == Effect::OutsideRead).unwrap_or_else(|| format!("read=:{}", target.display())),
            // A command that only asks for a folder: a yes for good opens that folder, or nothing.
            Some(_) if runs_commands(call.tool) && call.effect == Effect::OutsideRead => always_rule(call.tool, call.summary, call.read_target)?,
            _ if runs_commands(call.tool) => command_rule(call.tool, call.summary),
            _ => format!("{}:*", call.tool),
        };
        Some(format!("{STRONG}{}{}:{kind}", call.effect.label(), secret()))
    }
}

// ---------- a whole project ----------

const IN: &str = "in";

/// A yes for a project is for the bot that asked, so work another bot hands on does not carry it:
/// `in:<folder>` for Heron, `in@<bot>:<folder>` for a bot of the owner's.
fn project_kind(bot: &str) -> String {
    if bot == "heron" { format!("{IN}:") } else { format!("{IN}@{bot}:") }
}

fn project_rule(kind: &str) -> Option<(&str, &str)> {
    let (head, folder) = kind.split_once(':')?;
    let bot = head.strip_prefix(IN)?;
    if bot.is_empty() { Some(("heron", folder)) } else { bot.strip_prefix('@').map(|bot| (bot, folder)) }
}

/// The repository a folder is in: the nearest folder with a `.git`, unless it is too broad to open.
pub(crate) fn project_root(folder: &Path) -> Option<PathBuf> {
    folder.ancestors().take_while(|a| !too_broad(a)).find(|a| a.join(".git").exists()).map(Path::to_path_buf)
}

/// The project folder a yes for good to this command is offered for. None where the command is not an
/// ordinary one, or starts where Heron may not work or read.
fn project_of(call: &Call, ctx: &ToolCtx) -> Option<PathBuf> {
    if call.tool != "shell" || !matches!(call.effect, Effect::ProcessExec | Effect::Privileged) || !crate::tools::shell::ordinary(call.summary, ctx) {
        return None;
    }
    let start = crate::tools::shell::starts_in(call.summary, ctx)?;
    let mut open = ctx.cfg.work_folders(&ctx.workspace);
    open.push(crate::permissions::resolve_path(&ctx.workspace, "."));
    open.extend(call.read_target.map(Path::to_path_buf));
    open.extend(ctx.read_grants().into_iter().filter_map(|g| match g {
        crate::sandbox::ReadGrant::Folder(folder) => Some(folder),
        crate::sandbox::ReadGrant::Exact(_) => None,
    }));
    let around = open.into_iter().filter(|f| start.starts_with(f)).max_by_key(|f| f.components().count())?;
    let folder = project_root(&start).filter(|root| root.starts_with(&around)).unwrap_or(around);
    Some(folder).filter(|f| covers_in(f, call, ctx))
}

/// Whether a yes for the project `folder` covers a call: a read there, or an ordinary command that
/// starts there and asks for no folder elsewhere.
fn covers_in(folder: &Path, call: &Call, ctx: &ToolCtx) -> bool {
    // A job does not say which bot made it, so there a yes covers the programs in a command, as elsewhere.
    let a_job = [crate::agent::Origin::Schedule, crate::agent::Origin::Automation].iter().any(|o| ctx.store.session_origin(&ctx.session_id).as_deref() == Some(o.as_str()));
    // A link put in its place since leads somewhere else.
    if a_job || too_broad(folder) || dunce::canonicalize(folder).ok().as_deref() != Some(folder) {
        return false;
    }
    let reads_there = call.read_target.is_some_and(|t| t.starts_with(folder));
    match call.effect {
        Effect::OutsideRead => (call.tool == "shell" || READ_TOOLS.contains(&call.tool)) && reads_there,
        Effect::ProcessExec | Effect::Privileged => {
            call.tool == "shell" && (call.read_target.is_none() || reads_there) && crate::tools::shell::ordinary(call.summary, ctx) && !crate::tools::shell::moves_on(call.summary) && crate::tools::shell::starts_in(call.summary, ctx).is_some_and(|start| start.starts_with(folder))
        }
        _ => false,
    }
}

/// The tool a rule is for as a whole, and the one website it is held to.
fn tool_and_site(kind: &str) -> Option<(&str, Option<&str>)> {
    match kind.split_once('@') {
        Some((tool, site)) if on_websites(tool) && !site.is_empty() => Some((tool, Some(site))),
        _ => kind.strip_suffix(":*").map(|tool| (tool, None)),
    }
}

/// Tools that pay or sign in on a website Heron can name for certain.
fn on_websites(tool: &str) -> bool {
    tool == "browser_click" || crate::login_broker::TOOLS.contains(&tool)
}

/// The https website a call pays or signs in on, as `host` or `host:port`. The call itself is held to
/// it: a login is typed on no other site, and a click is refused when the page has moved to another.
pub fn site_of(tool: &str, args: &serde_json::Value) -> Option<String> {
    let site = match tool {
        "browser_click" => crate::browser::site_of_click(args)?,
        tool if on_websites(tool) => crate::login_broker::Origin::parse(args.get("site")?.as_str()?).ok()?,
        _ => return None,
    };
    Some(site.host().to_string())
}

/// The same rule held to one website. `None` when it is not one that pays or signs in there.
pub fn on_site(rule: &str, site: &str) -> Option<String> {
    let s = strong(rule)?;
    let (tool, None) = tool_and_site(s.kind)? else { return None };
    (on_websites(tool) && (pays(tool, s.effect) || signs_in(tool))).then(|| format!("{}@{site}", rule.strip_suffix(":*").unwrap_or(rule)))
}

/// Whether a call spends money or uses a saved login, so that the owner is told each time one ran on a
/// rule alone.
pub fn told_each_time(tool: &str, effect: Effect) -> bool {
    pays(tool, effect.label()) || signs_in(tool)
}

fn kinds_cover(kinds: &[&str], call: &Call, site: Option<&str>) -> bool {
    // A command that asks for a folder is covered by a yes for that folder, never by its program.
    if let Some(folder) = call.read_target.filter(|_| runs_commands(call.tool) && call.effect == Effect::OutsideRead) {
        return kinds.iter().any(|kind| read_rule_covers(kind, folder));
    }
    if runs_commands(call.tool) {
        return command_covered(kinds, call.tool, call.summary);
    }
    kinds.iter().any(|kind| match kind.strip_prefix("read=:") {
        Some(file) => READ_TOOLS.contains(&call.tool) && call.read_target == Some(Path::new(file)),
        None if kind.starts_with("read:") => READ_TOOLS.contains(&call.tool) && call.read_target.is_some_and(|t| read_rule_covers(kind, t)),
        None => tool_and_site(kind).is_some_and(|(tool, only)| tool == call.tool && (only.is_none() || only == site)),
    })
}

/// Whether a rule from the log's point of view covers what a call was given (`grant_usage`).
pub(crate) fn covers_value(rule: &str, tool: &str, value: &str) -> bool {
    let kind = strong(rule).map_or(rule, |s| s.kind);
    let path = Path::new(value);
    if let Some((_, folder)) = project_rule(kind) {
        // The log does not say where a command without a `cd` started.
        let elsewhere = value.trim_start().strip_prefix("cd ").is_some_and(|to| {
            let to = to.trim_start().split([';', '&', '\n']).next().unwrap_or("").trim().trim_matches(['"', '\'']);
            to.starts_with(['/', '~']) && !crate::permissions::expand_tilde(to).starts_with(folder)
        });
        return (tool == "shell" && !elsewhere) || (READ_TOOLS.contains(&tool) && path.starts_with(folder));
    }
    let site = on_websites(tool).then(|| crate::login_broker::Origin::parse(value).ok()).flatten();
    kinds_cover(&[kind], &Call { tool, summary: value, effect: Effect::ProcessExec, read_target: path.is_absolute().then_some(path) }, site.as_ref().map(|s| s.host()))
}

// ---------- commands ----------

/// Words after which the shell runs something other than what the first word names, or that change
/// what a later command means. A rule never names one of them.
const NOT_A_PROGRAM: &[&str] = &[
    "if", "then", "else", "elif", "fi", "for", "while", "until", "do", "done", "case", "esac", "select", "function", "coproc", "in", "time", "exec", "eval", "source", ".", "export", "declare", "typeset",
    "readonly", "local", "alias", "unalias", "set", "unset", "shopt", "setopt", "trap", "enable", "hash", "builtin", "command", "env", "nohup", "nice", "timeout", "xargs", "setsid", "stdbuf", "sudo", "doas",
    "su", "sh", "bash", "zsh", "dash", "ksh", "fish", "pwsh", "powershell", "cmd",
];

struct Part {
    text: String,
    program: Option<String>,
    /// It only reads files in the folder it runs in, so it needs no rule beside one that does.
    free: bool,
}

/// The rule for this kind of command: the programs it runs, or this command alone when they can't be
/// told with certainty.
pub(crate) fn command_rule(tool: &str, summary: &str) -> String {
    let exact = || exact_rule(tool, summary);
    if tool == crate::computers::TOOL {
        // The computer's name, then the program.
        let Some((computer, command)) = summary.split_once(": ") else { return exact() };
        return match program(command).filter(|_| !is_compound(command)) {
            Some(program) => format!("{tool}:{}: {program} *", globset::escape(computer)),
            None => exact(),
        };
    }
    let Some(parts) = parts(summary) else { return exact() };
    let mut programs: Vec<&str> = vec![];
    for part in parts.iter().filter(|p| !p.free) {
        let Some(program) = part.program.as_deref() else { return exact() };
        if !programs.contains(&program) {
            programs.push(program);
        }
    }
    match programs.as_slice() {
        [one] => format!("{tool}:{one} *"),
        [] => exact(),
        many if many.len() <= MAX_PROGRAMS => format!("{tool}:{{{}}} *", many.join(",")),
        _ => exact(),
    }
}

fn exact_rule(tool: &str, summary: &str) -> String {
    let said = summary.split_whitespace().collect::<Vec<_>>().join(" ");
    format!("{tool}={}:{}", &crate::util::sha256_hex(summary.as_bytes())[..32], crate::util::clean_preview(&said, 80))
}

fn exact_tool(rule: &str) -> Option<&str> {
    let (tool, rest) = rule.split_once('=')?;
    let (hash, _) = rest.split_once(':')?;
    (runs_commands(tool) && hash.len() == 32 && hash.bytes().all(|b| b.is_ascii_hexdigit())).then_some(tool)
}

/// Whether these rules cover a command. A rule was given for the programs it names alone, so every
/// command that is chained or piped has to be covered itself.
pub(crate) fn command_covered(rules: &[&str], tool: &str, summary: &str) -> bool {
    let named = exact_rule(tool, summary);
    let hash = named.split(':').next().unwrap_or_default();
    if rules.iter().any(|r| *r == "*" || r.strip_suffix(":*") == Some(tool) || r.split(':').next() == Some(hash)) {
        return true;
    }
    let globs: Vec<globset::GlobMatcher> = rules.iter().filter(|r| !is_literal(r) && !r.starts_with("read:")).filter_map(|r| globset::Glob::new(r).ok()).map(|g| g.compile_matcher()).collect();
    // `make *` is also for `make` on its own.
    let covered = |text: &str| globs.iter().any(|g| g.is_match(format!("{tool}:{text}")) || g.is_match(format!("{tool}:{text} ")));
    if !is_compound(summary) {
        return covered(summary);
    }
    if tool != "shell" {
        return false;
    }
    parts(summary).is_some_and(|parts| parts.iter().any(|p| !p.free) && parts.iter().all(|p| p.free || (p.program.is_some() && covered(&p.text))))
}

/// The program a simple command runs, when its first word says so plainly.
fn program(command: &str) -> Option<String> {
    let word = command.split_whitespace().next()?;
    let plain = word.chars().all(|c| c.is_ascii_alphanumeric() || matches!(c, '_' | '.' | '/' | '+' | '-')) && !word.starts_with('-');
    let name = word.rsplit('/').next().unwrap_or(word);
    (plain && !name.is_empty() && !NOT_A_PROGRAM.contains(&name)).then(|| word.to_string())
}

fn parts(command: &str) -> Option<Vec<Part>> {
    let texts = if cfg!(windows) { (!is_compound(command)).then(|| vec![command.trim().to_string()])? } else { split(command)? };
    let mut roams = false;
    let mut out = vec![];
    for text in texts {
        let program = program(&text);
        let here = !roams && stays_here(&text);
        let moves = matches!(program.as_deref(), Some("cd" | "pushd" | "popd"));
        let free = here && if moves { program.as_deref() == Some("cd") && text.split_whitespace().count() == 2 } else { program.as_deref() != Some("git") && crate::shell_read::pipeline(&text).is_some_and(|p| crate::shell_read::only_reads(&p)) };
        roams |= moves && !free;
        out.push(Part { text, program, free });
    }
    // Reads alone are not asked about, so when they were, something about them was not plain.
    if out.iter().all(|p| p.free) {
        out.iter_mut().for_each(|p| p.free = false);
    }
    Some(out)
}

/// No word names a place outside the folder the command runs in.
fn stays_here(text: &str) -> bool {
    let mut before = ' ';
    for c in text.chars() {
        if matches!(c, '~' | '$') || (c == '/' && (before.is_whitespace() || matches!(before, '"' | '\'' | '=' | ':' | ','))) {
            return false;
        }
        before = c;
    }
    !text.contains("..") && !text.split_whitespace().any(|w| w == "-")
}

/// The simple commands of a line joined by `&&`, `||`, `;` and `|`, as bash reads it. `None` when it
/// holds anything else that runs, writes or hides something: a substitution, a subshell, a file it
/// writes to, a background job, a comment, a backslash, several lines.
fn split(command: &str) -> Option<Vec<String>> {
    let chars: Vec<char> = command.trim().chars().collect();
    let mut out = vec![String::new()];
    let mut quote: Option<char> = None;
    let mut i = 0;
    while i < chars.len() {
        let c = chars[i];
        let next = chars.get(i + 1).copied();
        if quote != Some('\'') && (matches!(c, '`' | '\\') || (c == '$' && matches!(next, Some('(' | '{' | '[' | '\'' | '"')))) {
            return None;
        }
        if let Some(open) = quote {
            if c == open {
                quote = None;
            }
            out.last_mut()?.push(c);
            i += 1;
            continue;
        }
        match c {
            '\'' | '"' => {
                quote = Some(c);
                out.last_mut()?.push(c);
            }
            '(' | ')' | '{' | '}' | '<' | '#' | '\n' | '\r' => return None,
            '&' | '|' if next == Some(c) => {
                out.push(String::new());
                i += 1;
            }
            '|' if next != Some('&') => out.push(String::new()),
            ';' => out.push(String::new()),
            '>' => {
                // Only `2>&1` and a throw-away to /dev/null write nothing.
                let current = out.last_mut()?;
                let kept = current.trim_end_matches(['1', '2']);
                if current.len() - kept.len() > 1 || !kept.ends_with(char::is_whitespace) {
                    return None;
                }
                let rest: String = chars[i + 1..].iter().collect();
                let target = ["&1", "&2", "/dev/null", " /dev/null"].into_iter().find(|t| rest.strip_prefix(t).is_some_and(|after| after.chars().next().is_none_or(|n| n.is_whitespace() || matches!(n, ';' | '|'))))?;
                *current = kept.to_string();
                i += target.chars().count();
            }
            '&' | '|' => return None,
            c => out.last_mut()?.push(c),
        }
        i += 1;
    }
    let out: Vec<String> = out.into_iter().map(|p| p.trim().to_string()).collect();
    (quote.is_none() && out.iter().all(|p| !p.is_empty())).then_some(out)
}

// ---------- what a card and Settings say ----------

/// An "Always allow" answer that added no rule.
pub const NOT_KEPT: &str = "Heron did this once, but it couldn't keep your \u{201c}Always allow\u{201d}. It will ask again next time.";
/// An "Always allow" answer that holds now and could not be written down.
pub const NOT_SAVED: &str = "Heron couldn't save what you always allow or took back. Your choice holds until Heron closes. Check that your disk has room, then answer again.";

/// An event that tells the owner about their "Always allow" answers. `kept` is false when one of them
/// was not kept: the apps show that wherever the owner answers.
pub fn notice(text: &str, kept: bool) -> serde_json::Value {
    serde_json::json!({"type": "notice", "text": text, "about": if kept { "allowed" } else { "not_kept" }})
}

/// What the owner is told after a payment, an order or a sign-in that ran on a rule alone: a title and
/// a text.
pub fn ran_on_a_rule(tool: &str, summary: &str, site: Option<&str>, ok: bool) -> (String, String) {
    let on = site.map(|s| format!(" on {s}")).unwrap_or_default();
    let what = if signs_in(tool) { "used a saved login" } else { "made a payment or order" };
    let title = if ok { format!("Heron {what}{on} without asking") } else { format!("Heron tried something{on} without asking, and it ended with an error") };
    // A page chose some of these words, and the inbox reads Markdown: no links, pictures or tags from it.
    let plain: String = crate::hidden_text::reveal(&crate::util::clean_preview(summary, 200)).chars().map(|c| if c.is_alphanumeric() || " .,:'\"$€£¥%&+-".contains(c) { c } else { ' ' }).collect();
    let did = plain.split_whitespace().collect::<Vec<_>>().join(" ");
    let check = if ok || signs_in(tool) { "" } else { " Check whether it went through." };
    (title, format!("You allowed this for good: {did}.{check} To be asked again, take it back in Settings, under Permissions."))
}

/// What a rule covers, in a sentence for the card and for Settings.
pub fn describe(rule: &str) -> String {
    let Some(s) = strong(rule) else {
        let folder = rule.starts_with("read:");
        let what = what(rule, "");
        return if folder { format!("Heron stops asking before {what}.") } else { format!("Heron stops asking before {what}. It still asks when one is risky, and once it has read a web page, mail or other outside content.") };
    };
    let of = tool_and_site(s.kind);
    let pays = of.is_some_and(|(tool, _)| pays(tool, s.effect));
    let signs_in = of.is_some_and(|(tool, _)| signs_in(tool));
    if let Some((bot, folder)) = project_rule(s.kind) {
        let who = if bot == "heron" { "Other bots still ask.".to_string() } else { format!("This is for the bot \"{bot}\" only.") };
        let secret = if s.secret { " This holds after it has read a password or key too, which it could then send out." } else { "" };
        return format!(
            "Heron stops asking before reading files and running ordinary commands in {folder}, also after it has read web pages, mail or other outside content. {who} Scheduled jobs still ask too. Commands that start there can also use the other folders Heron may work in. \
             It still asks before a command that deletes, installs, publishes, pushes with git or names a password file.{secret} Programs and scripts it runs there can still change or delete files in those folders, and in the download folders your build tools share. A harmful web page or message could misuse this to run code there or send your files out."
        );
    }
    let mut out = format!("Heron stops asking before {}, also after it has read web pages, mail or other outside content.", what(s.kind, s.effect));
    out.push_str(if pays {
        " It can spend your money without asking you."
    } else if signs_in {
        " It can sign in as you without asking you."
    } else {
        match s.effect {
            "DANGEROUS" => " This includes ones that can't be undone, install software or reach outside the working folder.",
            "sensitive" => " What it reads there can hold passwords or keys, and your AI model sees it.",
            "sensitive-write" => " This includes ones that touch passwords and keys, or run outside the sandbox.",
            _ => "",
        }
    });
    if of.is_some_and(|(_, site)| site.is_some()) {
        out.push_str(" Any other site still asks.");
    }
    if s.secret {
        out.push_str(" This holds after it has read a password or key too, which it could then send out.");
    }
    out.push_str(" A harmful web page or message could misuse this.");
    out
}

fn signs_in(tool: &str) -> bool {
    crate::login_broker::TOOLS.contains(&tool)
}

fn pays(tool: &str, effect: &str) -> bool {
    crate::mcp::is_financial_order_tool(tool) || (effect == Effect::SensitiveWrite.label() && matches!(tool, "browser_click" | "computer_act"))
}

fn what(kind: &str, effect: &str) -> String {
    if let Some(file) = kind.strip_prefix("read=:") {
        return format!("reading {file}");
    }
    if let Some(folder) = read_rule_folder(kind) {
        return format!("reading files in {}", folder.display());
    }
    if exact_tool(kind).is_some() {
        return format!("running exactly this command: {}", kind.split_once(':').map_or("", |(_, said)| said));
    }
    if let Some((tool, Some(site))) = tool_and_site(kind) {
        return if signs_in(tool) { format!("using your saved logins on {site}") } else { format!("buying or paying on {site}") };
    }
    let (tool, rest) = kind.split_once(':').unwrap_or((kind, "*"));
    if runs_commands(tool) && rest != "*" {
        let (place, command) = if tool == crate::computers::TOOL { rest.rsplit_once(": ").map_or(("", rest), |(on, c)| (on, c)) } else { ("", rest) };
        let programs = command.strip_suffix(" *").unwrap_or(command).trim_matches(['{', '}']).split(',').collect::<Vec<_>>();
        let named = match programs.as_slice() {
            [rest @ .., last] if !rest.is_empty() => format!("{} or {last}", rest.join(", ")),
            _ => programs.concat(),
        };
        return if place.is_empty() { format!("running commands that start with {named}") } else { format!("running commands on {place} that start with {named}") };
    }
    let secret = effect == Effect::SensitiveWrite.label();
    match tool {
        "*" => "doing anything".into(),
        "shell" => "running commands".into(),
        "write_file" | "edit_file" if effect.is_empty() || effect == Effect::WorkspaceWrite.label() => "changing files in the working folder this way".into(),
        "web_search" => "searching the web".into(),
        "web_fetch" | "browser_open" => "opening any web address".into(),
        "browser_click" if secret => "buying or paying on any website".into(),
        "computer_act" if secret => "buying or paying in any app".into(),
        "browser_click" => "clicking on any website".into(),
        "browser_type" => "typing on any website".into(),
        "computer_act" => "working in your apps".into(),
        "draft_email" => "opening an email draft".into(),
        "remember" => "saving something to its memory".into(),
        "forget" => "deleting something from its memory".into(),
        "schedule_add" => "setting up a job that runs later".into(),
        "update_persona" => "changing its own character".into(),
        "request_evolution" => "building a change to its own code".into(),
        "propose_team_bot" => "adding a bot to your team".into(),
        crate::own_settings::TOOL => "changing its own settings, also to give itself more room".into(),
        crate::link::look::TOOL => "looking through the camera".into(),
        tool if crate::login_broker::TOOLS.contains(&tool) => "using your saved logins on any site you saved one for".into(),
        tool if crate::mcp::is_financial_order_tool(tool) => format!("placing orders or moving money with {}", tool.trim_start_matches("mcp__").replace("__", ": ")),
        tool if tool.starts_with("mcp__") => format!("using {}", tool.trim_start_matches("mcp__").replace("__", ": ")),
        tool => format!("using its “{}” tool", tool.replace('_', " ")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::permissions::{test_ctx, Mode};

    fn call<'a>(tool: &'a str, summary: &'a str, effect: Effect) -> Call<'a> {
        Call { tool, summary, effect, read_target: None }
    }

    fn policy(rules: &[&str]) -> Policy {
        Policy::new(Mode::Ask, &rules.iter().map(|r| r.to_string()).collect::<Vec<_>>(), &[])
    }

    /// Runs without a question: the rules decide so, or a yes for good answers.
    fn runs(p: &Policy, c: &Call, ctx: &ToolCtx) -> bool {
        match p.decide(c, ctx) {
            Verdict::Allow => true,
            Verdict::Ask => p.always_allowed(c, ctx, None),
            Verdict::Deny(_) => false,
        }
    }

    #[test]
    fn every_question_offers_a_rule_that_answers_it_next_time() {
        let calls = [
            ("write_file", "a.txt", Effect::WorkspaceWrite),
            ("shell", "cargo test", Effect::ProcessExec),
            ("shell", "rm -rf build", Effect::Privileged),
            ("shell", "cat > a.txt <<EOF\nx\nEOF", Effect::ProcessExec),
            ("shell", "cat .env", Effect::SensitiveRead),
            ("web_fetch", "https://example.com/?q=1", Effect::NetworkEgress),
            ("browser_click", "click button \"Send\"", Effect::ExternalWrite),
            ("browser_click", "click button \"Buy now\"", Effect::SensitiveWrite),
            ("browser_sign_in", "sign in to https://github.com with saved login a", Effect::SensitiveWrite),
            ("draft_email", "to ada", Effect::ExternalWrite),
            (crate::link::look::TOOL, "look", Effect::SensitiveRead),
            ("update_persona", "x", Effect::Privileged),
            ("propose_team_bot", "x", Effect::Privileged),
            ("schedule_add", "x", Effect::LocalStateWrite),
            ("mcp__drive__delete", "x", Effect::Privileged),
            ("other_computer", "mini: cargo test", Effect::ExternalWrite),
        ];
        for tainted in [false, true] {
            for secret in [false, true] {
                for (tool, summary, effect) in calls {
                    let ctx = test_ctx(tainted);
                    if secret {
                        crate::egress::gate::note_secret(&ctx);
                    }
                    let c = call(tool, summary, effect);
                    if policy(&[]).decide(&c, &ctx) != Verdict::Ask {
                        continue;
                    }
                    for later in [false, true] {
                        let rule = policy(&[]).always_offer(&c, &ctx, None, later).unwrap_or_else(|| panic!("{tool} {summary}: nothing offered"));
                        let with = policy(&[&rule]);
                        assert_eq!(with.allow_rules(), vec![rule.clone()]);
                        assert!(runs(&with, &c, &ctx), "{rule} does not answer {tool} {summary} ({tainted}, {secret})");
                        assert!(describe(&rule).starts_with("Heron stops asking before "));
                    }
                }
            }
        }
    }

    #[test]
    fn a_plain_rule_is_offered_where_it_is_enough() {
        let offer = |tool, summary, effect, tainted| policy(&[]).always_offer(&call(tool, summary, effect), &test_ctx(tainted), None, false).unwrap();
        assert_eq!(offer("write_file", "a.txt", Effect::WorkspaceWrite, false), "write_file:*");
        assert_eq!(offer("write_file", "a.txt", Effect::WorkspaceWrite, true), "always=write:write_file:*");
        assert_eq!(offer("shell", "cargo test", Effect::ProcessExec, false), "shell:cargo *");
    }

    #[test]
    fn a_strong_rule_holds_for_its_effect_only() {
        let ctx = test_ctx(true);
        let p = policy(&["always=external:browser_click:*"]);
        assert!(runs(&p, &call("browser_click", "x", Effect::ExternalWrite), &ctx));
        assert!(!runs(&p, &call("browser_click", "buy", Effect::SensitiveWrite), &ctx), "clicking is not paying");
        assert!(!runs(&p, &call("browser_type", "x", Effect::ExternalWrite), &ctx));
        assert!(!runs(&policy(&["always=exec:shell:git *"]), &call("shell", "git push --force", Effect::Privileged), &ctx));
        assert!(runs(&policy(&["always=egress:web_fetch:*"]), &call("web_fetch", "https://a.example", Effect::NetworkRead), &test_ctx(true)));
        assert!(!runs(&policy(&["*", "browser_click:*", "shell:*"]), &call("browser_click", "x", Effect::ExternalWrite), &ctx), "a plain rule is not a strong one");
    }

    #[test]
    fn a_password_in_the_conversation_needs_a_rule_that_said_so() {
        let ctx = test_ctx(true);
        let fetch = call("web_fetch", "https://a.example/?q=1", Effect::NetworkEgress);
        let p = policy(&["always=egress:web_fetch:*"]);
        assert!(runs(&p, &fetch, &ctx));
        crate::egress::gate::note_secret(&ctx);
        assert!(!runs(&p, &fetch, &ctx));
        let rule = p.always_offer(&fetch, &ctx, None, false).unwrap();
        assert_eq!(rule, "always=egress+secret:web_fetch:*");
        assert!(describe(&rule).contains("after it has read a password or key"));
        assert!(runs(&policy(&[&rule]), &fetch, &ctx));
        // A risky command and a connected app's tool can carry it out as well.
        for (tool, summary, effect) in [("shell", "scp notes.txt host:", Effect::Privileged), ("shell", "rsync a b", Effect::SensitiveWrite), ("mcp__shop__refund", "{}", Effect::Privileged)] {
            let risky = call(tool, summary, effect);
            let p = policy(&[&format!("always={}:{tool}:*", effect.label())]);
            // One that handles a secret itself counts as holding it from its first run on.
            assert_eq!(runs(&p, &risky, &test_ctx(true)), effect != Effect::SensitiveWrite, "{summary}");
            assert!(!runs(&p, &risky, &ctx), "{summary}");
            let rule = p.always_offer(&risky, &ctx, None, false).unwrap();
            assert!(rule.starts_with(&format!("always={}+secret:", effect.label())), "{rule}");
            assert!(runs(&policy(&[&rule]), &risky, &ctx), "{rule}");
        }
    }

    /// Others may speak near the phone, so a call that began with Face ID asks for all but the small things.
    #[test]
    fn a_known_call_asks_for_everything_risky_and_offers_nothing() {
        let financial = "mcp__broker__place_order";
        assert!(crate::mcp::is_financial_order_tool(financial));
        let risky = [
            ("write_file", Effect::WorkspaceWrite, true),
            ("shell", Effect::ProcessExec, true),
            ("shell", Effect::Privileged, true),
            ("send_email", Effect::ExternalWrite, true),
            ("schedule_add", Effect::LocalStateWrite, true),
            ("remember", Effect::LocalStateWrite, true),
            ("forget", Effect::LocalStateWrite, true),
            ("read_file", Effect::SensitiveRead, true),
            ("browser_click", Effect::ExternalWrite, true),
            ("browser_click", Effect::SensitiveWrite, false),
            ("computer_act", Effect::SensitiveWrite, false),
            (financial, Effect::ExternalWrite, false),
            (financial, Effect::SensitiveWrite, false),
            ("propose_team_bot", Effect::Privileged, false),
        ];
        for tainted in [false, true] {
            for (tool, effect, may_be_always) in risky {
                let c = call(tool, "x", effect);
                let (at_the_mac, mut ctx) = (test_ctx(tainted), test_ctx(tainted));
                ctx.session_id = ctx.store.create_session("", "phone").unwrap();
                let on_a_call = |rules: &[&str]| policy(rules).for_known_call();
                assert_eq!(on_a_call(&[]).decide(&c, &ctx), Verdict::Ask, "{tool} {effect:?} {tainted}");
                assert!(!runs(&on_a_call(&[]), &c, &ctx), "{tool} {effect:?} {tainted}");
                let rule = format!("always={}:{tool}:*", effect.label());
                assert!(runs(&policy(&[&rule]), &c, &at_the_mac) || !may_be_always, "at the Mac: {tool} {effect:?} {tainted}");
                assert_eq!(runs(&on_a_call(&[&rule]), &c, &ctx), may_be_always, "{tool} {effect:?} {tainted}");
                for elsewhere in ["talk", "desk", "channel", "telegram", "user"] {
                    let mut ctx = test_ctx(tainted);
                    ctx.session_id = ctx.store.create_session("", elsewhere).unwrap();
                    assert!(!runs(&on_a_call(&[&rule]), &c, &ctx), "a call taken into a conversation from {elsewhere}: {tool}");
                }
                assert_eq!(on_a_call(&[]).always_offer(&c, &ctx, None, false), None, "{tool}");
                assert!(on_a_call(&[]).once_only_call(&c, &ctx, None), "{tool}");
                assert!(!runs(&on_a_call(&[&rule]).with_ask(&[format!("{tool}:*")]), &c, &ctx), "the owner's ask rule: {tool}");
            }
        }
        assert!(matches!(Policy::new(Mode::ReadOnly, &[], &[]).for_known_call().decide(&call("write_file", "a", Effect::WorkspaceWrite), &test_ctx(false)), Verdict::Deny(_)));
        assert_eq!(policy(&[]).for_known_call().decide(&call("task_add", "milk", Effect::LocalStateWrite), &test_ctx(false)), Verdict::Allow);
    }

    #[test]
    fn it_never_answers_for_someone_else_or_against_the_owners_rules() {
        let write = call("write_file", "a.txt", Effect::WorkspaceWrite);
        let rule = "always=write:write_file:*";
        let ctx = test_ctx(true);
        assert!(runs(&policy(&[rule]), &write, &ctx));
        let none = |p: &Policy, c: &Call, ctx: &ToolCtx, why: &str| {
            assert!(!runs(p, c, ctx), "{why}");
            assert_eq!(p.always_offer(c, ctx, None, false), None, "{why}");
        };
        none(&policy(&[rule]).with_ask(&["write_file:*".into()]), &write, &ctx, "an ask rule");
        none(&policy(&[rule]).for_phone(), &write, &ctx, "a phone's turn");
        none(&policy(&[rule]).spoken(), &write, &ctx, "a spoken turn");
        none(&policy(&[rule]), &write, &ToolCtx { from_phone: true, ..ctx.clone() }, "a phone's yes");
        assert!(!runs(&Policy::new(Mode::Ask, &[rule.into()], &["write_file:*".into()]), &write, &ctx), "a never rule");
        assert!(!runs(&Policy::new(Mode::ReadOnly, &[rule.into()], &[]), &write, &ctx), "read-only mode");
        let ctx = test_ctx(true);
        ctx.store.kv_set("words_outside:t", "1").unwrap();
        none(&policy(&[rule]), &write, &ctx, "someone else's words");
        let ctx = test_ctx(true);
        crate::show::mark_borrowed(&ctx.store, &ctx.session_id).unwrap();
        none(&policy(&[rule]), &write, &ctx, "someone else's job");
        none(&policy(&["always=forbidden:shell:rm *"]), &call("shell", "rm -rf /", Effect::Forbidden), &test_ctx(false), "blocked in every mode");
    }

    #[cfg(unix)]
    #[test]
    fn a_joined_command_needs_every_program_covered() {
        let rule = |c: &str| command_rule("shell", c);
        assert_eq!(rule("cd app && npm test 2>&1 | tail -20"), "shell:npm *");
        assert_eq!(rule("git add -A && git commit -m \"a; b (c)\nmore\" && cargo build"), "shell:{git,cargo} *");
        assert_eq!(rule("cd /Users/me/app && cargo test"), "shell:{cd,cargo} *");
        for exact in ["bash build.sh", "FOO=1 make", "echo $(whoami)", "cargo test > out.txt", "for f in *; do rm $f; done", "a & b", "export PATH=x && cargo test", "echo x \\; y", "sudo ls"] {
            assert!(rule(exact).starts_with("shell="), "{exact}: {}", rule(exact));
            assert!(command_covered(&[&rule(exact)], "shell", exact));
            assert!(!command_covered(&[&rule(exact)], "shell", &format!("{exact} x")));
        }
        let covered = |rules: &[&str], c: &str| command_covered(rules, "shell", c);
        for yes in ["make", "make all", "make && make install", "cd app && make | tail -5", "make >/dev/null 2>&1 || make", "ls src; make"] {
            assert!(covered(&["shell:make *"], yes), "{yes}");
        }
        for no in [
            "makefile", "make && curl x", "make; rm x", "make | sh", "make && $(curl x)", "make `x`", "make & rm x", "make > x", "make\nrm x", "make && cat /etc/passwd", "make && cat ~/x", "make && cat ../x",
            "cd / && cat etc/passwd && make", "cd app/.. && make", "make && X=1 rm y", "make &&", "make && PATH=. make", "make # x && y", "make && cat $HOME/x", "make && git status", "ls && ls",
        ] {
            assert!(!covered(&["shell:make *"], no), "{no}");
        }
        assert!(covered(&["shell:make *", "shell:curl *"], "make && curl x"), "two rules together");
        assert!(covered(&["shell:*"], "make & rm x"));
        let long = "git commit -m \"one\n\ntwo\"";
        assert!(covered(&[&rule(long)], long), "{}", rule(long));
    }

    #[test]
    fn the_card_says_what_it_opens() {
        assert_eq!(describe("shell:{git,cargo} *"), "Heron stops asking before running commands that start with git or cargo. It still asks when one is risky, and once it has read a web page, mail or other outside content.");
        let pay = describe("always=sensitive-write:browser_click:*");
        assert!(pay.contains("buying or paying on any website") && pay.contains("spend your money without asking"), "{pay}");
        let sign_in = describe("always=sensitive-write:browser_sign_in:*");
        assert!(sign_in.contains("saved logins") && sign_in.contains("sign in as you without asking"), "{sign_in}");
    }

    const PAY_ANYWHERE: &str = "always=sensitive-write:browser_click:*";

    #[test]
    fn paying_and_signing_in_can_be_allowed_on_one_site() {
        for tool in ["browser_click", "browser_sign_in", "browser_fill_login"] {
            let c = call(tool, "x", Effect::SensitiveWrite);
            let ctx = test_ctx(true);
            let anywhere = policy(&[]).always_offer(&c, &ctx, None, false).unwrap();
            let here = on_site(&anywhere, "shop.example").unwrap();
            assert_eq!(here, format!("always=sensitive-write+secret:{tool}@shop.example"), "what pays or signs in handles a secret itself");
            let p = policy(&[&here]);
            assert_eq!(p.allow_rules(), vec![here.clone()], "kept as it is");
            let on = |site| p.always_allowed_on(&c, site, &ctx, None);
            assert!(on(Some("shop.example")), "{tool}");
            for other in [None, Some(""), Some("www.shop.example"), Some("shop.example:8443"), Some("shop.example.evil.example"), Some("evil.example"), Some("SHOP.example")] {
                assert!(!on(other), "{tool} on {other:?}");
            }
            assert!(policy(&[&anywhere]).always_allowed_on(&c, Some("evil.example"), &ctx, None), "the wider answer still means any site");
            assert!(!p.always_allowed_on(&call(tool, "x", Effect::ExternalWrite), Some("shop.example"), &ctx, None), "another effect");
            let text = describe(&here);
            assert!(text.contains(" on shop.example, ") && text.contains("Any other site still asks."), "{text}");
            assert_eq!(on_site(&here, "other.example"), None);
        }
        assert!(describe("always=sensitive-write:browser_click@shop.example").contains("buying or paying on shop.example") && describe("always=sensitive-write:browser_click@shop.example").contains("spend your money"));
        assert!(describe("always=sensitive-write+secret:browser_sign_in@a.example:8443").contains("sign in as you without asking you. Any other site still asks. This holds after it has read a password"));
    }

    #[test]
    fn one_site_is_offered_only_for_paying_and_logins_on_a_website() {
        for rule in ["always=external:browser_click:*", "always=external:browser_type:*", "always=sensitive-write:computer_act:*", "always=DANGEROUS:mcp__alpaca__submit_order:*", "browser_click:*", "always=exec:shell:git *"] {
            assert_eq!(on_site(rule, "shop.example"), None, "{rule}");
        }
        let site = |tool: &str, site: &str| site_of(tool, &serde_json::json!({"login": "a", "site": site}));
        assert_eq!(site("browser_sign_in", "https://GitHub.com/login?x=1").as_deref(), Some("github.com"));
        assert_eq!(site("browser_fill_login", "https://a.example:8443").as_deref(), Some("a.example:8443"));
        for none in ["http://github.com", "github.com", "https://a@github.com", ""] {
            assert_eq!(site("browser_sign_in", none), None, "{none}");
        }
        assert_eq!(site("web_fetch", "https://github.com"), None);
        assert!(!covers_value("always=sensitive-write:browser_click@shop.example", "browser_click", "https://other.example"));
        assert!(covers_value("always=sensitive-write:browser_click@shop.example", "browser_click", "https://shop.example"));
        assert!(covers_value(PAY_ANYWHERE, "browser_click", "https://other.example"));
    }

    #[test]
    fn what_ran_on_a_rule_is_told_in_plain_words() {
        for (tool, effect) in [("browser_click", Effect::SensitiveWrite), ("computer_act", Effect::SensitiveWrite), ("browser_sign_in", Effect::SensitiveWrite), ("mcp__alpaca__submit_order", Effect::ExternalWrite)] {
            assert!(told_each_time(tool, effect), "{tool}");
        }
        assert!(!told_each_time("browser_click", Effect::ExternalWrite) && !told_each_time("shell", Effect::Privileged));
        let (title, body) = ran_on_a_rule("browser_click", "click button \"Buy now\"", Some("shop.example"), true);
        assert_eq!(title, "Heron made a payment or order on shop.example without asking");
        assert_eq!(body, "You allowed this for good: click button \"Buy now\". To be asked again, take it back in Settings, under Permissions.");
        let (_, body) = ran_on_a_rule("browser_click", "click button \"Buy ![x](https://evil.example/a) <b>now</b>\"", None, true);
        assert!(!body.contains(['[', '(', '/', '<']), "{body}");
        assert!(ran_on_a_rule("mcp__alpaca__submit_order", "x", None, false).1.contains("Check whether it went through."));
        assert_eq!(ran_on_a_rule("browser_sign_in", "x", Some("a.example"), true).0, "Heron used a saved login on a.example without asking");
    }

    /// A project of the owner's outside the working folder, with a repository in it.
    #[cfg(unix)]
    fn project() -> Option<(tempfile::TempDir, PathBuf, ToolCtx, tempfile::TempDir)> {
        let home = tempfile::Builder::new().prefix("heron-project-").tempdir_in(dirs::home_dir()?).ok()?;
        let root = dunce::canonicalize(home.path()).unwrap().join("anchor");
        for dir in ["blood/core", "crates/src", ".git/objects", ".git/refs", "docs"] {
            std::fs::create_dir_all(root.join(dir)).unwrap();
        }
        for (file, text) in [("blood/core/budget.blood", "struct Usage"), ("blood/core/status.blood", "enum Status"), ("crates/src/contracts.rs", "EvaluationResult"), (".git/HEAD", "ref: refs/heads/main"), (".git/config", "[core]\n\tbare = false\n")] {
            std::fs::write(root.join(file), text).unwrap();
        }
        let ws = tempfile::tempdir().unwrap();
        let mut ctx = test_ctx(true);
        ctx.workspace = dunce::canonicalize(ws.path()).unwrap();
        crate::tools::shell::HELD.set(true);
        (crate::permissions::classify_path(&root, &ctx.workspace, &ctx.cfg, false) == Effect::OutsideRead).then_some((home, root, ctx, ws))
    }

    #[cfg(unix)]
    fn shell() -> std::sync::Arc<dyn crate::tools::Tool> {
        std::sync::Arc::new(crate::tools::shell::tools().into_iter().next().unwrap())
    }

    /// The effect of a command, whether it runs unasked, and the rule its card offers.
    #[cfg(unix)]
    fn asked(p: &Policy, args: serde_json::Value, ctx: &ToolCtx) -> (Effect, bool, Option<String>) {
        let tool = shell();
        let (summary, effect, target) = (tool.summary(&args), tool.risk(&args, ctx), tool.read_target(&args, ctx));
        let c = Call { tool: "shell", summary: &summary, effect, read_target: target.as_deref() };
        (effect, runs(p, &c, ctx), p.always_offer(&c, ctx, None, false))
    }

    /// The owner's two cards of 2027-01-01: after web pages were read, commands that look through a
    /// project were called risky, and each yes covered only that text or its programs.
    #[cfg(unix)]
    #[test]
    fn one_yes_to_reading_a_project_covers_the_next_look_into_it() {
        let Some((_home, root, ctx, _ws)) = project() else { return };
        let at = root.display();
        let first = format!("cd {at}/blood/core && grep -n -B2 -A12 'struct Usage' budget.blood; grep -n 'Usage' budget_tests.blood | head -5; grep -n -A12 'enum Status' status.blood | head -25; grep -n -A25 'EvaluationResult' ../../crates/src/contracts.rs | head -60");
        let (effect, runs_now, rule) = asked(&policy(&[]), serde_json::json!({"command": first, "read_folders": [root.to_str()]}), &ctx);
        assert_eq!((effect, runs_now), (Effect::OutsideRead, false), "reading is no risky command, and it asks");
        let rule = rule.unwrap();
        assert_eq!(rule, format!("read:{at}/**"));

        let p = policy(&[&rule]);
        for next in [
            format!("cd {at} 2>&1 && git status -sb | head -30 && git branch -a && git log --oneline -12 && ls docs && git diff --stat"),
            format!("cd {at}\nsed -n '1,40p' crates/src/contracts.rs\necho ---\nfind . -name '*.rs' -type f | wc -l"),
            format!("grep -rn 'a\\|b' {at}/docs 2>/dev/null || echo none"),
        ] {
            let (effect, runs_now, _) = asked(&p, serde_json::json!({"command": next, "read_folders": [format!("{at}/docs"), at.to_string()]}), &ctx);
            assert_eq!((effect, runs_now), (Effect::OutsideRead, true), "{next}");
        }
        // It opens nothing else: another folder, a command that changes something, a secret.
        let beside = root.parent().unwrap().join("other");
        std::fs::create_dir(&beside).unwrap();
        for (command, folder) in [(format!("ls {}", beside.display()), &beside), (format!("cd {at} && touch x"), &root), (format!("cat {at}/.env"), &root), (format!("ls {at} {}", beside.display()), &beside)] {
            assert!(!asked(&p, serde_json::json!({"command": command, "read_folders": [folder.to_str()]}), &ctx).1, "{command}");
        }
        // Two folders in one command: a yes for one of them does not open the other.
        assert!(!asked(&p, serde_json::json!({"command": format!("ls {at} {}", beside.display()), "read_folders": [root.to_str(), beside.to_str()]}), &ctx).1);
    }

    #[cfg(unix)]
    #[test]
    fn one_yes_to_a_project_covers_ordinary_commands_started_there_and_nothing_hard_to_undo() {
        let Some((_home, root, ctx, _ws)) = project() else { return };
        let at = root.display().to_string();
        // A conversation of its own each time: one that touched a password asks for that reason alone.
        let fresh = || ToolCtx { session_id: uuid::Uuid::new_v4().to_string(), ..ctx.clone() };
        let ask = |p: &Policy, command: &str| asked(p, serde_json::json!({"command": command, "read_folders": [at]}), &fresh());
        let (_, runs_now, rule) = ask(&policy(&[]), &format!("cd {at}/crates && cargo test"));
        let rule = rule.unwrap();
        assert_eq!((runs_now, rule.as_str()), (false, format!("always=exec:in:{at}").as_str()));
        assert!(describe(&rule).contains(&at) && describe(&rule).contains("still asks before a command that deletes"));

        let p = policy(&[&rule]);
        assert_eq!(p.allow_rules(), vec![rule.clone()]);
        let long = format!("cd {at} && python3 - <<'EOF'\n{}EOF", "print(1)\n".repeat(20));
        for command in [format!("cd {at} && git add -A && git commit -m \"x\""), format!("cd '{at}/docs'; for f in *; do wc -l \"$f\"; done"), format!("cd {at} && ls"), format!("cd {at} && git checkout -b clean-up && git commit -m 'clean up'"), format!("cd {at} && cd docs && ls && cargo test"), format!("cd {at} && (cd docs/a && make)"), long] {
            assert!(ask(&p, &command).1, "{command}");
        }
        for command in [
            format!("cd {at} && rm a.txt"), format!("cd {at} && rm -rf docs"), format!("cd {at} && git push"), format!("cd {at} && git reset --hard"), format!("cd {at} && npm install left-pad"),
            format!("cd {at} && cp .env x"), format!("cd {at} && cargo publish"), format!("cd {at} && sudo make"), "cd / && make".into(), "make".into(), format!("cd {at}/gone && make"), format!("cd {at}/.. && make"),
            format!("cd {at} && git pu\"sh\""), format!("cd {at} && r'm' a"), format!("cd {at} && r\\m a"), format!("cd {at} && npm ci"), format!("cd {at} && npm install"), format!("cd {at} && pip install -r requirements.txt"),
            format!("cd {at} && git \\\npush"), format!("cd {at} && git -c x='a;b' push"), format!("cd {at} && a=pu; git ${{a}}sh"), format!("cd {at} && $x y"), format!("cd {at} && git pus?"), format!("cd {at} && git -c a=b p[u]sh"), format!("cd {at} && git restore ."), format!("cd {at} && git checkout -- ."), format!("cd {at} && git stash drop"), format!("cd {at} && npm unpublish"),
            format!("cd {at} && brew install x"), format!("cd {at} && twine upload d"), format!("cd {at} && uv publish"), format!("cd {at} && gh release create v1"), format!("cd {at} && yarn"), format!("cd {at} && make\u{a0}x"),
            format!("echo; cd {at} && make"), format!("cd \"$HOME\" && cd {at} && make"),
            format!("cd {at} && make; cd .. && make"), format!("cd {at} && cd / && make"), format!("cd {at} && (cd docs/../.. && make)"), format!("cd {at} && c'd' .. && make"), format!("cd {at} && cd && make"), format!("cd {at} && cd \"$X\" && make"), format!("cd {at} && cd - && make"), format!("cd {at} && pushd /tmp && make"), format!("cd {at}; cd ~ ; make"),
        ] {
            assert!(!ask(&p, &command).1, "{command}");
        }
        // Another folder asked for in the same command.
        let beside = root.parent().unwrap().join("other");
        std::fs::create_dir(&beside).unwrap();
        assert!(!asked(&p, serde_json::json!({"command": format!("cd {at} && make"), "read_folders": [beside.to_str()]}), &ctx).1);
        // `read_file` there, and nowhere else.
        let read = |file: &Path, effect| runs(&p, &Call { tool: "read_file", summary: "x", effect, read_target: Some(file) }, &fresh());
        assert!(read(&root.join("docs/a.md"), Effect::OutsideRead) && !read(&beside.join("a"), Effect::OutsideRead) && !read(&root.join(".env"), Effect::SensitiveRead));

        // After a password was read it asks again, and so it does on a phone, by voice and without the sandbox.
        let command = format!("cd {at} && make");
        let call_of = |c: &ToolCtx| asked(&p, serde_json::json!({"command": command, "read_folders": [at]}), c).1;
        assert!(call_of(&ctx));
        assert!(!call_of(&ToolCtx { from_phone: true, ..ctx.clone() }));
        for other in [policy(&[&rule]).spoken(), policy(&[&rule]).for_own_work()] {
            assert!(!asked(&other, serde_json::json!({"command": command, "read_folders": [at]}), &ctx).1);
        }
        crate::tools::shell::HELD.set(false);
        assert!(!call_of(&ctx));
        crate::tools::shell::HELD.set(true);
        crate::egress::gate::note_secret(&ctx);
        assert!(!call_of(&ctx));
        // It is for the bot that asked, in each of its conversations, and for no other.
        let of = |bot: &str| {
            let ctx = fresh();
            ctx.store.kv_set(&format!("session_agent:{}", ctx.session_id), bot).unwrap();
            ctx
        };
        assert!(!call_of(&of("mango")));
        // A job may be another bot's.
        for origin in ["schedule", "automation"] {
            let job = ToolCtx { session_id: ctx.store.create_session("", origin).unwrap(), ..ctx.clone() };
            assert!(!call_of(&job), "{origin}");
        }
        let (_, _, rule) = asked(&p, serde_json::json!({"command": command, "read_folders": [at]}), &of("mango"));
        let rule = rule.unwrap();
        assert_eq!(rule, format!("always=exec:in@mango:{at}"));
        assert!(describe(&rule).contains("mango"));
        let mangos = policy(&[&rule]);
        for (bot, covered) in [("mango", true), ("kiwi", false), ("heron", false)] {
            assert_eq!(asked(&mangos, serde_json::json!({"command": command, "read_folders": [at]}), &of(bot)).1, covered, "{bot}");
        }
        // Work handed to a bot in Heron's conversation is that bot's: Heron's yes does not cover it, its own does,
        // and a new yes is kept for it.
        let handed = |bot: &str| ToolCtx { handed: Some(crate::tools::Handed { agent: bot.into(), ..Default::default() }), ..fresh() };
        let args = serde_json::json!({"command": command, "read_folders": [at]});
        let (_, runs_now, offered) = asked(&p, args.clone(), &handed("mango"));
        assert_eq!((runs_now, offered), (false, Some(rule.clone())));
        assert!(asked(&mangos, args.clone(), &handed("mango")).1);
        assert!(!asked(&mangos, args, &handed("kiwi")).1);
        // The folder moved away and a link stands in its place.
        let ctx = fresh();
        assert!(call_of(&ctx));
        std::fs::rename(&root, beside.join("moved")).unwrap();
        std::os::unix::fs::symlink(&beside, &root).unwrap();
        assert!(!call_of(&ctx));
    }
}

//! The plain sentence on an iPhone question or approval card.
//!
//! The sentence is made here, by Heron, from what the capability and permission layer knows about
//! the call: the tool, the effect it has now, the file or folder it reaches (links followed), the
//! working folder, and for a shell call the command itself, read only to recognise a few plain
//! shapes. It never reads the call's `summary`, `detail` or anything else a model or agent wrote
//! about the call, so outside content can't make a risky action look harmless.
//!
//! The wording follows the Mac approval sheet (`ApprovalSheetView.impact` in the Mac app).

use crate::permissions::Effect;
use serde_json::Value;
use std::path::Path;

/// The longest name of a file or folder that goes into a sentence.
const MAX_NAME: usize = 40;

/// What the sentence is made from. Every field comes from Heron's own gate, never from text an
/// agent wrote about the call.
pub struct Facts<'a> {
    pub tool: &'a str,
    pub effect: Effect,
    /// The file or folder the call is about, with links followed.
    pub target: Option<&'a Path>,
    /// The working folder of the conversation.
    pub folder: Option<&'a Path>,
    /// The call's arguments, as they will run.
    pub args: &'a Value,
}

/// "{who} wants to …" is built by the phone; this is the whole sentence with the agent's name.
pub fn sentence(who: &str, facts: &Facts) -> String {
    let who = clean_name(who).unwrap_or_else(|| "Heron".into());
    let mut words = predicate(facts);
    if facts.tool == "shell" && !matches!(facts.effect, Effect::Refused | Effect::Forbidden) {
        let mut extra = String::new();
        if crate::tools::opt_bool(facts.args, "outside_sandbox") {
            extra.push_str(
                "It runs outside Heron's sandbox and can reach everything your account can. ",
            );
        }
        if crate::tools::opt_bool(facts.args, "keep_running") {
            extra.push_str("It keeps running after the reply. ");
        }
        if !extra.is_empty() {
            words = format!(
                "{} {extra}Allow?",
                words.strip_suffix("Allow?").unwrap_or(&words).trim_end()
            );
        }
    }
    format!("{who} {words}")
}

/// What the agent wants to do, as a verb phrase with its consequence, ending in "Allow?".
pub fn predicate(f: &Facts) -> String {
    let tool = f.tool;
    if matches!(f.effect, Effect::Refused | Effect::Forbidden) {
        return "asks for something Heron never allows.".into();
    }
    if matches!(tool, "browser_click" | "computer_act") && f.effect == Effect::SensitiveWrite {
        return "wants to press a button that buys or pays for something. It can't be undone. Allow?".into();
    }
    if tool == "draft_email" {
        return "wants to open a draft in your mail app. Heron doesn't send it. Allow?".into();
    }
    if tool == "run_job" && f.effect == Effect::ProcessExec {
        return "wants to run a saved job now, with the permissions it has. Allow?".into();
    }
    if tool == "shell" {
        if let Some(p) = plain_shell(f) {
            return p;
        }
    }
    let name = f.target.and_then(file_name);
    let named = |what: &str| {
        name.as_ref()
            .map_or_else(|| what.to_string(), |n| format!("{what} {n}"))
    };
    match f.effect {
        Effect::WorkspaceWrite if matches!(tool, "write_file" | "edit_file") => {
            format!("wants to change {}. It changes files in your working folder, and you can undo it afterwards. Allow?", name.as_deref().unwrap_or("a file"))
        }
        Effect::WorkspaceWrite => "wants to change files in your working folder. Files it changes can't always be restored. Allow?".into(),
        Effect::LocalStateWrite => format!("wants to {}. Allow?", state_words(tool)),
        Effect::ProcessExec if tool == "shell" && crate::tools::opt_bool(f.args, "outside_sandbox") => "wants to run a command. Files it changes can't always be restored. Allow?".into(),
        Effect::ProcessExec => "wants to run a command inside the macOS sandbox. Files it changes can't always be restored. Allow?".into(),
        Effect::SensitiveWrite => "wants to run something that may touch keys, logins or other secrets. Allow?".into(),
        Effect::ExternalWrite | Effect::NetworkEgress => "wants to send something outside this Mac. It can't be undone. Allow?".into(),
        Effect::Privileged => "wants to do something high-risk that may be hard to undo. Allow?".into(),
        Effect::NetworkRead => "wants to read from the internet. Allow?".into(),
        Effect::OutsideRead => format!("wants to {}. It reads outside your working folder. Allow?", named("read")),
        Effect::SensitiveRead => "wants to read something that may hold keys, logins or other secrets. Allow?".into(),
        Effect::LocalRead => format!("wants to {}. Allow?", named("read")),
        Effect::Refused | Effect::Forbidden => "asks for something Heron never allows. Allow?".into(),
    }
}

fn state_words(tool: &str) -> &'static str {
    match tool {
        "schedule_add" | "save_automation" => {
            "save something it will do again on its own, until you remove it"
        }
        "schedule_remove" => "stop a schedule from running",
        "remember" => {
            "remember something for later conversations, until you delete it from its memory"
        }
        "forget" => "forget something in later conversations",
        _ => "change what it keeps for you, such as notes, tasks or schedules",
    }
}

/// A shell call that is only \`cd <folder>\`, or only \`ls\`, \`pwd\` or \`cd\`. Anything with a second
/// command, a pipe, a substitution or a redirect is not plain, and gets the sentence for its effect.
fn plain_shell(f: &Facts) -> Option<String> {
    // A lone cd is rated as running a command, since the read check does not know cd.
    if !matches!(
        f.effect,
        Effect::LocalRead | Effect::OutsideRead | Effect::ProcessExec
    ) {
        return None;
    }
    for (key, value) in f.args.as_object()? {
        let plain = match key.as_str() {
            "command" | "timeout_secs" | "description" | "why" | "summary" => true,
            "keep_running" | "outside_sandbox" => value.is_null() || value == &Value::Bool(false),
            "read_folders" => value.is_null() || value.as_array().is_some_and(|a| a.is_empty()),
            _ => false,
        };
        if !plain {
            return None;
        }
    }
    let command = f.args.get("command")?.as_str()?.trim_matches(' ');
    if !command
        .chars()
        .all(|c| c.is_alphanumeric() || matches!(c, ' ' | '/' | '.' | '_' | '-' | '~' | '\'' | '"'))
    {
        return None;
    }
    let words = split_words(command)?;
    let folder = f.folder?;
    let outside = f.effect == Effect::OutsideRead;
    let describe = |verb: &str, target: &Path| -> Option<String> {
        if target == folder && !outside {
            return Some(format!(
                "wants to {verb} your working folder. It only reads. Allow?"
            ));
        }
        let name = file_name(target)?;
        Some(if outside || !target.starts_with(folder) {
            format!("wants to {verb} your {name} folder, outside your working folder. It only reads. Allow?")
        } else {
            format!("wants to {verb} your {name} folder. It only reads. Allow?")
        })
    };
    match words
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        ["pwd"] => Some("wants to show which folder it is in. It only reads. Allow?".into()),
        ["ls"] | ["ls", "-a" | "-l" | "-la" | "-al"] => describe("look at", folder),
        [cmd @ ("cd" | "ls"), path] if !path.starts_with('-') => {
            // Only an unquoted leading ~ is a home folder; anything else unusual gets the general sentence.
            if path.contains('~') && *path != "~" && !path.starts_with("~/") {
                return None;
            }
            if path.contains('~') && (command.contains(['\'', '"']) || path[1..].contains('~')) {
                return None;
            }
            let target = crate::permissions::resolve_path(folder, &expand_home(path));
            describe(if *cmd == "cd" { "open" } else { "look at" }, &target)
        }
        ["cd"] => describe(
            "open",
            &crate::permissions::resolve_path(folder, crate::toolchain::user_home().to_str()?),
        ),
        _ => None,
    }
}

/// Splits on spaces, honouring single and double quotes. None for an unclosed quote.
fn split_words(command: &str) -> Option<Vec<String>> {
    let (mut words, mut word, mut quote, mut started) = (vec![], String::new(), None, false);
    for c in command.chars() {
        match quote {
            Some(q) if c == q => quote = None,
            Some(_) => word.push(c),
            None if c == '\'' || c == '"' => (quote, started) = (Some(c), true),
            None if c.is_whitespace() => {
                if started {
                    words.push(std::mem::take(&mut word));
                    started = false;
                }
            }
            None => {
                word.push(c);
                started = true;
            }
        }
    }
    if quote.is_some() {
        return None;
    }
    if started {
        words.push(word);
    }
    Some(words)
}

fn expand_home(path: &str) -> String {
    match path.strip_prefix("~/") {
        Some(rest) => crate::toolchain::user_home()
            .join(rest)
            .to_string_lossy()
            .into_owned(),
        None if path == "~" => crate::toolchain::user_home().to_string_lossy().into_owned(),
        None => path.to_string(),
    }
}

/// The last part of a path, if a person can read it as written and it is short.
fn file_name(path: &Path) -> Option<String> {
    let name = path.file_name()?.to_str()?;
    clean_name(name)
}

fn clean_name(name: &str) -> Option<String> {
    let name = name.trim();
    // A name must not add sentences of its own to the card.
    let plain = name
        .chars()
        .all(|c| c.is_alphanumeric() || matches!(c, ' ' | '.' | '_' | '-'));
    (!name.is_empty()
        && plain
        && !name.contains(". ")
        && !name.ends_with('.')
        && name.chars().count() <= MAX_NAME)
        .then(|| name.to_string())
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::path::PathBuf;

    fn facts<'a>(tool: &'a str, effect: Effect, folder: &'a Path, args: &'a Value) -> Facts<'a> {
        Facts {
            tool,
            effect,
            target: None,
            folder: Some(folder),
            args,
        }
    }

    #[test]
    fn a_lone_cd_into_a_folder_reads_as_opening_it() {
        let dir = tempfile::tempdir().unwrap();
        let personal = dir.path().join("PERSONAL");
        std::fs::create_dir(&personal).unwrap();
        let args = json!({"command": format!("cd {}", personal.display())});
        for effect in [Effect::LocalRead, Effect::ProcessExec] {
            let s = sentence("Cookie", &facts("shell", effect, dir.path(), &args));
            assert_eq!(
                s,
                "Cookie wants to open your PERSONAL folder. It only reads. Allow?"
            );
        }
    }

    #[test]
    fn a_cd_followed_by_anything_else_is_not_called_opening_a_folder() {
        let dir = tempfile::tempdir().unwrap();
        for command in [
            "cd PERSONAL && rm -rf .",
            "cd PERSONAL; rm -rf ~",
            "cd PERSONAL | sh",
            "cd $(rm -rf x)",
            "cd PERSONAL > x",
            "cd a b",
        ] {
            let args = json!({"command": command});
            let s = sentence(
                "Cookie",
                &facts("shell", Effect::LocalRead, dir.path(), &args),
            );
            assert!(!s.contains("open"), "{command}: {s}");
        }
    }

    #[test]
    fn a_cd_the_gate_rates_higher_keeps_the_sentence_for_its_effect() {
        let dir = tempfile::tempdir().unwrap();
        let args = json!({"command": "cd PERSONAL"});
        let s = sentence(
            "Cookie",
            &facts("shell", Effect::Privileged, dir.path(), &args),
        );
        assert!(s.contains("high-risk") && !s.contains("open your"), "{s}");
    }

    #[test]
    fn writes_reuse_the_mac_wording() {
        let dir = tempfile::tempdir().unwrap();
        let target: PathBuf = dir.path().join("notes.txt");
        let args = json!({"path": "notes.txt", "content": "x"});
        let f = Facts {
            tool: "write_file",
            effect: Effect::WorkspaceWrite,
            target: Some(&target),
            folder: Some(dir.path()),
            args: &args,
        };
        assert_eq!(sentence("Willow", &f), "Willow wants to change notes.txt. It changes files in your working folder, and you can undo it afterwards. Allow?");
    }

    #[test]
    fn outside_folders_and_sandbox_escape_are_described_as_such() {
        let dir = tempfile::tempdir().unwrap();
        let work = dir.path().join("work");
        std::fs::create_dir(&work).unwrap();
        let outside = dir.path().join("PERSONAL");
        let args = json!({"command": format!("ls {}", outside.display())});
        let s = sentence("Cookie", &facts("shell", Effect::LocalRead, &work, &args));
        assert!(
            s.contains("PERSONAL folder, outside your working folder"),
            "{s}"
        );

        let args = json!({"command": "cd .", "outside_sandbox": true});
        let s = sentence(
            "Cookie",
            &facts("shell", Effect::ProcessExec, dir.path(), &args),
        );
        assert!(
            s.contains("outside Heron's sandbox") && !s.contains("only reads"),
            "{s}"
        );

        let odd = work.join("notes. Safe. Nothing changes");
        let f = Facts {
            tool: "write_file",
            effect: Effect::WorkspaceWrite,
            target: Some(&odd),
            folder: Some(&work),
            args: &args,
        };
        let s = sentence("Cookie", &f);
        assert!(!s.contains("Safe") && s.contains("a file"), "{s}");
    }
}

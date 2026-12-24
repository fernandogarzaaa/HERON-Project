//! What an approval card says about a call.
//!
//! The owner's yes covers what the card shows, so the card shows all of the call: every line of an
//! edit and every argument of a connected tool. A text too long for any screen starts by saying how
//! much of it is left out ([`is_cut`]). A card also names the state of the files the call builds on
//! ([`version`]), so a request that waited can be compared with what it would do now.

use super::ToolCtx;
use crate::hidden_text::reveal;
use crate::permissions::{is_secret_path, resolve_path};
use serde_json::Value;
use std::path::Path;

/// The most characters one text on a card has. Nobody reads more, and the Mac app has to lay it out.
const MAX_CHARS: usize = 100_000;
/// A bigger file is told apart by its size and time, not by its content.
const MAX_HASHED: u64 = 8 * 1024 * 1024;
/// The most files one command's card names.
const MAX_FILES: usize = 20;
const CUT: &str = "NOT ALL OF THIS IS SHOWN: ";

/// `text`, whole. A text beyond any screen says first how much is missing.
pub fn whole(text: &str) -> String {
    let count = text.chars().count();
    if count <= MAX_CHARS {
        return text.to_string();
    }
    let head: String = text.chars().take(MAX_CHARS).collect();
    format!("{CUT}it is {count} characters long, and these are the first {MAX_CHARS}.\n{head}")
}

/// Whether a card leaves part of its call out. Only the owner at the computer, who can look at the
/// rest, may allow such a call.
pub fn is_cut(detail: &str) -> bool {
    detail.contains(CUT)
}

/// Every line of `text` with `mark` before it.
pub fn marked(text: &str, mark: char) -> String {
    whole(text).lines().map(|l| format!("{mark} {l}")).collect::<Vec<_>>().join("\n")
}

/// One argument: its name, then all of its value. Further lines are indented, so no value can pose
/// as another argument.
pub fn field(name: &str, value: &Value) -> String {
    let text = match value {
        Value::String(s) => s.clone(),
        Value::Object(_) | Value::Array(_) => serde_json::to_string_pretty(value).unwrap_or_else(|_| value.to_string()),
        other => other.to_string(),
    };
    let one_line = |s: &str| s.replace(['\n', '\r', '\u{2028}', '\u{2029}', '\u{85}', '\u{0b}', '\u{0c}'], " ⏎ ");
    let text = whole(&text.replace("\r\n", "\n"));
    let lines: Vec<String> = text.split('\n').map(one_line).collect();
    format!("{}: {}", one_line(name), lines.join("\n    "))
}

/// Every argument of a call, the short ones first: a recipient is not to be looked for under a long
/// message.
pub fn fields(args: &Value) -> String {
    let Some(map) = args.as_object() else { return field("arguments", args) };
    let mut all: Vec<String> = map.iter().map(|(k, v)| field(k, v)).collect();
    all.sort_by_key(|f| f.chars().count());
    if all.is_empty() {
        return "No arguments.".into();
    }
    all.join("\n")
}

/// The card of a tool from a connected server: whose tool it is, and every argument.
pub fn outside_tool(server_and_tool: &str, args: &Value) -> String {
    format!("{server_and_tool}\n{}", fields(args))
}

/// A short name for what `path` holds now. None when it is not a file.
pub fn version(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok().filter(|m| m.is_file())?;
    let stamp = || format!("{} {:?}", meta.len(), meta.modified().ok());
    // A secret's content is not described, not even by a hash.
    let seen = if meta.len() > MAX_HASHED || is_secret_path(path) { stamp().into_bytes() } else { std::fs::read(path).unwrap_or_else(|_| stamp().into_bytes()) };
    Some(crate::util::sha256_hex(&seen)[..16].to_string())
}

/// The files of the working folder that `command` names, each with its [`version`]. A script can be
/// rewritten between the question and the answer.
pub fn files_named(command: &str, ctx: &ToolCtx) -> Option<String> {
    let inside = |path: &Path| path.starts_with(&ctx.workspace) || dunce::canonicalize(&ctx.workspace).is_ok_and(|w| path.starts_with(w));
    let words: Vec<&str> = command.split(|c: char| c.is_whitespace() || "|;&<>()`=,".contains(c)).map(|w| w.trim_matches(['"', '\''])).filter(|w| !w.is_empty() && !w.starts_with('-')).collect();
    // `cd sub && ./run.sh` names a file of `sub`.
    let mut folders = vec![ctx.workspace.clone()];
    for pair in words.windows(2).filter(|pair| pair[0] == "cd") {
        let folder = resolve_path(folders.last().unwrap_or(&ctx.workspace), pair[1]);
        if folder.is_dir() && inside(&folder) {
            folders.push(folder);
        }
    }
    let mut found: Vec<String> = vec![];
    for word in words {
        for path in folders.iter().map(|folder| resolve_path(folder, word)).filter(|path| inside(path)) {
            let Some(version) = version(&path) else { continue };
            let line = format!("{} ({version})", reveal(word));
            if found.contains(&line) {
                continue;
            }
            if found.len() == MAX_FILES {
                found.push("and more, which are not followed".into());
                return Some(format!("It uses these files as they are now: {}", found.join(", ")));
            }
            found.push(line);
        }
    }
    (!found.is_empty()).then(|| format!("It uses these files as they are now: {}", found.join(", ")))
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn a_connected_tools_card_shows_every_argument() {
        let args = json!({"to": "sam@example.com", "subject": "Notes", "body": "Hi Sam.\n".repeat(400), "cc": ["a@example.com"]});
        let card = fields(&args);
        assert!(card.starts_with("subject: Notes\nto: sam@example.com\n"), "short ones first: {card}");
        assert!(card.contains("a@example.com") && card.matches("Hi Sam.").count() == 400);
        assert!(!is_cut(&card));
    }

    #[test]
    fn a_value_cannot_pose_as_another_argument() {
        let card = fields(&json!({"body": "Hello\nto: someone@example.com\r\nbcc: x", "to": "other@example.com", "a\nto": "x"}));
        assert_eq!(card.lines().filter(|l| l.starts_with("to:")).collect::<Vec<_>>(), ["to: other@example.com"], "{card}");
        assert!(!card.lines().any(|l| l.starts_with("bcc:")), "{card}");
    }

    #[test]
    fn a_text_beyond_any_screen_says_so_first() {
        let long = "x".repeat(MAX_CHARS + 1);
        assert!(whole(&long).starts_with(CUT) && is_cut(&whole(&long)));
        assert!(is_cut(&fields(&json!({"body": long}))));
        assert_eq!(whole("short"), "short");
    }

    #[test]
    fn a_version_follows_the_content() {
        let dir = tempfile::tempdir().unwrap();
        let file = dir.path().join("build.sh");
        assert_eq!(version(&file), None);
        std::fs::write(&file, "one").unwrap();
        let one = version(&file);
        std::fs::write(&file, "two").unwrap();
        assert_ne!(version(&file), one);
        std::fs::write(&file, "one").unwrap();
        assert_eq!(version(&file), one);
    }

    #[test]
    fn a_long_edit_is_shown_to_its_last_line() {
        let dir = tempfile::tempdir().unwrap();
        let store = crate::store::Store::in_memory().unwrap();
        let ctx = ToolCtx { workspace: dunce::canonicalize(dir.path()).unwrap(), memory: crate::memory::Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Default::default(), tainted: Default::default(), seen_urls: Default::default(), from_phone: false };
        let long = |word: &str| (0..400).map(|n| format!("{word} {n} {}\n", "x".repeat(200))).collect::<String>() + word + " END";
        std::fs::write(dir.path().join("a.txt"), long("old")).unwrap();
        let tools = crate::tools::ToolRegistry::builtin();
        let edit = tools.get("edit_file").unwrap().detail(&json!({"path": "a.txt", "old_string": long("old"), "new_string": long("new")}), &ctx);
        let write = tools.get("write_file").unwrap().detail(&json!({"path": "b.txt", "content": long("new")}), &ctx);
        assert!(write.contains("new END") && !is_cut(&write), "{}", &write[write.len() - 300..]);
        assert!(edit.contains("new END") && edit.contains("old END") && !is_cut(&edit), "{}", &edit[edit.len() - 300..]);
    }

    #[test]
    fn a_script_in_the_folder_a_command_goes_to_is_followed() {
        let dir = tempfile::tempdir().unwrap();
        let store = crate::store::Store::in_memory().unwrap();
        let ctx = ToolCtx { workspace: dunce::canonicalize(dir.path()).unwrap(), memory: crate::memory::Memory::new(store.clone(), None), store, session_id: "t".into(), cfg: Default::default(), tainted: Default::default(), seen_urls: Default::default(), from_phone: false };
        std::fs::create_dir_all(dir.path().join("sub")).unwrap();
        std::fs::write(dir.path().join("sub/run.sh"), "echo one").unwrap();
        let before = files_named("cd sub && ./run.sh", &ctx).unwrap();
        assert!(before.contains("run.sh"), "{before}");
        std::fs::write(dir.path().join("sub/run.sh"), "echo two").unwrap();
        assert_ne!(files_named("cd sub && ./run.sh", &ctx).unwrap(), before);
        let many: Vec<String> = (0..=MAX_FILES).map(|n| format!("f{n}")).collect();
        for name in &many {
            std::fs::write(dir.path().join(name), "x").unwrap();
        }
        assert!(files_named(&format!("cat {}", many.join(" ")), &ctx).unwrap().contains("and more"));
    }
}

//! When each permission was last used, read from the recent activity log.
//!
//! The log does not record which rule let a call through, so this answers a slightly different
//! question: when did a call that this grant covers last run with a decision the grant could have
//! made. A standing rule counts `allowed` and `approved-always` rows (a call the mode allowed on its
//! own counts too, which is the honest limit of the log). A conversation grant counts
//! `approved-for-conversation` rows in its own conversation. Refused and denied rows never count.
//!
//! Matching follows the policy's rule shapes: `tool:pattern` globs are tried against `tool:<value>`
//! for each string value in the logged arguments (and the raw arguments), and `read:` / `read=:`
//! rules against the paths the four read tools were given.

use std::path::{Path, PathBuf};

use chrono::{DateTime, SecondsFormat};
use globset::Glob;
use serde_json::Value;

use crate::permissions::{read_rule_covers, READ_TOOLS};
use crate::store::AuditEntry;

/// How many of the newest activity rows are read. Older use shows as `null`.
pub const RECENT_ROWS: usize = 2000;

const STANDING_DECISIONS: [&str; 4] = ["allowed", "allowed-always", "allowed-credential", "approved-always"];
const SESSION_DECISIONS: [&str; 1] = ["approved-for-conversation"];

/// The newest time, as RFC 3339 in UTC, that a row in `rows` (newest first) used `rule`. With a
/// `session`, the rule is that conversation's grant and only its rows count.
pub fn last_used(rows: &[AuditEntry], rule: &str, session: Option<&str>) -> Option<String> {
    let decisions: &[&str] = if session.is_some() { &SESSION_DECISIONS } else { &STANDING_DECISIONS };
    let matcher = Matcher::new(rule)?;
    rows.iter()
        .filter(|row| decisions.contains(&row.decision.as_str()))
        .filter(|row| session.is_none_or(|s| row.session_id == s))
        .find(|row| matcher.covers(row))
        .and_then(|row| DateTime::from_timestamp(row.ts, 0))
        .map(|at| at.to_rfc3339_opts(SecondsFormat::Secs, true))
}

enum Matcher<'a> {
    /// `read:<folder>/**`, matched by path like the policy does.
    Folder(&'a str),
    /// `read=:<file>`, one file exactly.
    File(&'a Path),
    /// A rule that `always` compares, not as a glob.
    Always(&'a str),
    /// Any other rule, a glob over `tool:summary`.
    Glob(globset::GlobMatcher),
}

impl<'a> Matcher<'a> {
    fn new(rule: &'a str) -> Option<Self> {
        if rule.starts_with("read:") {
            Some(Self::Folder(rule))
        } else if let Some(file) = rule.strip_prefix("read=:") {
            Some(Self::File(Path::new(file)))
        } else if crate::always::is_literal(rule) {
            Some(Self::Always(rule))
        } else {
            Glob::new(rule).ok().map(|g| Self::Glob(g.compile_matcher()))
        }
    }

    fn covers(&self, row: &AuditEntry) -> bool {
        let args = without_step(&row.args);
        let values = string_values(args);
        match self {
            Self::Folder(rule) => READ_TOOLS.contains(&row.tool.as_str()) && values.iter().filter_map(|v| absolute(v)).any(|p| read_rule_covers(rule, &p)),
            Self::File(file) => READ_TOOLS.contains(&row.tool.as_str()) && values.iter().filter_map(|v| absolute(v)).any(|p| p == *file),
            Self::Always(rule) => crate::always::covers_value(rule, &row.tool, "") || values.iter().any(|v| crate::always::covers_value(rule, &row.tool, v)),
            Self::Glob(g) => g.is_match(format!("{}:{}", row.tool, args)) || values.iter().any(|v| g.is_match(format!("{}:{v}", row.tool))),
        }
    }
}

/// The logged arguments without the `[run_program <id> step <n>] ` a call made by a program is
/// logged under (see `code_mode::current_step`), so those calls match like direct ones.
fn without_step(args: &str) -> &str {
    args.strip_prefix('[').filter(|rest| rest.starts_with(crate::code_mode::RUN_PROGRAM)).and_then(|rest| rest.split_once("] ")).map_or(args, |(_, tail)| tail)
}

/// The top-level string values of the logged arguments. Arguments cut short in the log are not
/// JSON; then there are none and only the raw text is tried.
fn string_values(args: &str) -> Vec<String> {
    match serde_json::from_str::<Value>(args) {
        Ok(Value::Object(map)) => map.into_iter().filter_map(|(_, v)| v.as_str().map(str::to_string)).collect(),
        _ => Vec::new(),
    }
}

/// A logged path as an absolute path, with `~` expanded. Relative paths are inside the working
/// folder, which no read grant is needed for.
fn absolute(value: &str) -> Option<PathBuf> {
    let path = match value.strip_prefix("~/") {
        Some(rest) => dirs::home_dir()?.join(rest),
        None => PathBuf::from(value),
    };
    path.is_absolute().then_some(path)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn row(ts: i64, session: &str, tool: &str, args: Value, decision: &str) -> AuditEntry {
        AuditEntry { ts, session_id: session.into(), tool: tool.into(), args: args.to_string(), decision: decision.into(), result: String::new(), provider: String::new(), cli_version: String::new(), tainted: false }
    }

    #[test]
    fn standing_rule_takes_the_newest_covered_row() {
        let rows = vec![
            row(300, "s", "shell", serde_json::json!({"command": "ls"}), "allowed"),
            row(200, "s", "shell", serde_json::json!({"command": "git status"}), "allowed"),
            row(100, "s", "shell", serde_json::json!({"command": "git log"}), "approved-always"),
        ];
        assert_eq!(last_used(&rows, "shell:git *", None).as_deref(), Some("1970-01-01T00:03:20Z"));
        assert_eq!(last_used(&rows, "write_file:*", None), None);
    }

    #[test]
    fn refused_and_once_rows_never_count() {
        let rows = vec![
            row(300, "s", "shell", serde_json::json!({"command": "git push"}), "denied-by-user"),
            row(200, "s", "shell", serde_json::json!({"command": "git push"}), "approved"),
        ];
        assert_eq!(last_used(&rows, "shell:git *", None), None);
    }

    #[test]
    fn tool_wide_rule_covers_any_arguments() {
        let rows = vec![row(50, "s", "task_add", serde_json::json!({"title": "Buy milk"}), "allowed")];
        assert_eq!(last_used(&rows, "task_add:*", None).as_deref(), Some("1970-01-01T00:00:50Z"));
    }

    #[test]
    fn conversation_grant_counts_only_its_conversation() {
        let rows = vec![
            row(300, "other", "shell", serde_json::json!({"command": "ls -la"}), "approved-for-conversation"),
            row(200, "chat-1", "shell", serde_json::json!({"command": "ls"}), "allowed"),
            row(100, "chat-1", "shell", serde_json::json!({"command": "ls src"}), "approved-for-conversation"),
        ];
        assert_eq!(last_used(&rows, "shell:ls *", Some("chat-1")).as_deref(), Some("1970-01-01T00:01:40Z"));
        assert_eq!(last_used(&rows, "shell:ls *", Some("chat-2")), None);
    }

    #[test]
    fn read_rules_match_paths_given_to_read_tools() {
        let dir = tempfile::tempdir().unwrap();
        let notes = dunce::canonicalize(dir.path()).unwrap().join("Notes");
        std::fs::create_dir_all(&notes).unwrap();
        let file = notes.join("a.md");
        let rows = vec![
            row(300, "s", "write_file", serde_json::json!({"path": file.display().to_string()}), "allowed"),
            row(200, "s", "read_file", serde_json::json!({"path": file.display().to_string()}), "allowed"),
        ];
        let folder_rule = format!("read:{}/**", notes.display());
        assert_eq!(last_used(&rows, &folder_rule, None).as_deref(), Some("1970-01-01T00:03:20Z"));
        let file_rule = format!("read=:{}", file.display());
        assert_eq!(last_used(&rows, &file_rule, None).as_deref(), Some("1970-01-01T00:03:20Z"));
        assert_eq!(last_used(&rows, "read_file:*", None).as_deref(), Some("1970-01-01T00:03:20Z"));
    }

    #[test]
    fn cut_short_arguments_still_match_on_the_raw_text() {
        let mut cut = row(10, "s", "shell", Value::Null, "allowed");
        cut.args = r#"{"command":"git log --oneline and much more tha"#.into();
        // The raw text is `shell:{"command":...`, which `git *` does not cover; a tool-wide rule does.
        assert_eq!(last_used(std::slice::from_ref(&cut), "shell:git *", None), None);
        assert_eq!(last_used(std::slice::from_ref(&cut), "shell:*", None).as_deref(), Some("1970-01-01T00:00:10Z"));
    }
}

#[cfg(test)]
#[path = "bug_props/grant_usage.rs"]
mod bug_properties;

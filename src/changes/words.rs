//! What the timeline says: what kind of change a call was, one plain sentence for it, and, for a
//! change Heron can't take back, the honest reason.

/// The kind of thing a tool changes. The screens pick an icon by it.
pub fn kind_of(tool: &str) -> &'static str {
    match tool {
        "write_file" | "edit_file" | "create_document" | "create_slides" => "file",
        "remember" | "forget" => "memory",
        "task_add" | "task_update" => "task",
        "schedule_add" | "schedule_remove" | "save_automation" => "reminder",
        "save_skill" => "skill",
        "update_persona" => "character",
        "propose_team_bot" => "character",
        "save_meeting_notes" | "create_artifact" | "update_artifact" => "notes",
        "draft_email" => "message",
        "shell" | "dev_server" | "vm_exec" | "vm_task" | "vm_gui" => "command",
        crate::computers::TOOL => "command",
        t if t.starts_with("browser_") => "web",
        t if t.starts_with("computer_") => "app",
        t if t.starts_with("phone_") || t.starts_with("microsoft_") => "app",
        t if t.starts_with("mcp__") => "connected",
        _ => "other",
    }
}

/// Tools whose every real change leaves an undo record. A row of one of these without a record
/// changed nothing (a memory that already said it, a task that was not there), or failed before it
/// wrote, so the timeline leaves it out. `forget` is not here: it changes something and keeps no copy.
pub fn always_recorded(tool: &str) -> bool {
    matches!(
        tool,
        "write_file" | "edit_file" | "create_document" | "create_slides" | "remember" | "task_add" | "task_update" | "schedule_add" | "schedule_remove" | "save_automation" | "save_skill" | "update_persona" | "save_meeting_notes"
    )
}

/// A registered server can itself contain two underscores. For older rows there may
/// be no matching registration left, so avoid guessing who sent what on ambiguous names.
fn connected_app(tool: &str) -> Option<(String, String)> {
    let wire = tool.strip_prefix("mcp__")?;
    if let Some(meta) = crate::mcp::mcp_tool_meta(tool) {
        return Some((crate::mcp::sanitize(&meta.server), crate::mcp::sanitize(&meta.tool)));
    }
    let (server, action) = wire.split_once("__")?;
    if action.contains("__") || server.is_empty() || action.is_empty() {
        return None;
    }
    Some((server.into(), action.into()))
}

fn sends(action: &str) -> bool {
    let a = action.to_ascii_lowercase();
    // A saved draft was not sent.
    matches!(
        a.as_str(),
        "send" | "send_email" | "send_mail" | "send_message" | "post_message"
            | "reply" | "reply_all" | "reply_to_email" | "reply_to_message"
            | "forward" | "forward_email" | "forward_message"
    )
}

/// Why this change can't be taken back. A call that did not finish may have done nothing, or all of it.
pub fn cannot(tool: &str, finished: bool) -> String {
    match tool {
        "forget" => "Heron keeps no copy of something it was asked to forget.".into(),
        "draft_email" => "I opened a draft in your mail app. I didn't send it.".into(),
        "shell" => "Heron keeps no copy of what a command changes.".into(),
        crate::computers::TOOL => "This ran on another computer, and Heron keeps no copy of what it changed.".into(),
        "work_split" | "work_message" | "work_stop" => "This started, told or stopped a helper. What it changed stays in its own copy until you bring it in.".into(),
        "create_artifact" => "You can delete it under Artifacts.".into(),
        "update_artifact" => "The version before is kept. Open it under Artifacts to restore it.".into(),
        crate::own_settings::TOOL => "Change it back in Settings or ask your bot to do it.".into(),
        "dev_server" => "This started or stopped a program. There is nothing to put back.".into(),
        "vm_exec" | "vm_task" | "vm_gui" => "This happened inside the virtual machine, not on your Mac.".into(),
        t if t.starts_with("browser_") => "This happened on a website, so it can only be reversed there.".into(),
        t if t.starts_with("computer_") => "This happened in another app. That app's own Undo may still work.".into(),
        t if t.starts_with("microsoft_") && !finished => "This did not finish. Look in the Microsoft app to see what was done.".into(),
        crate::microsoft::tool::SEND => "Already sent. Heron can't unsend it.".into(),
        crate::microsoft::tool::ADD => "This was done in your Microsoft apps, so it can only be reversed there.".into(),
        t if t.starts_with("phone_") => "This happened on your iPhone, so it can only be reversed there.".into(),
        t => match connected_app(t) {
            Some((app, _)) if !finished => format!("This did not finish. Look in {} to see what was done.", app_name(&app)),
            Some((_, action)) if sends(&action) => "Already sent. Heron can't unsend it.".into(),
            Some((app, _)) => format!("This was done in {}, so it can only be reversed there.", app_name(&app)),
            None => "Heron can't take this back.".into(),
        },
    }
}

fn app_name(app: &str) -> String {
    let words = app.replace(['_', '-'], " ");
    let mut chars = words.trim().chars();
    chars.next().map(|c| c.to_uppercase().collect::<String>() + chars.as_str()).unwrap_or_else(|| "the connected app".into())
}

fn file_name(path: &str) -> &str {
    path.rsplit(['/', '\\']).find(|s| !s.is_empty()).unwrap_or(path)
}

/// The sentence for a file: whether Heron made it or changed it.
pub fn file_title(path: &str, existed: bool) -> String {
    format!("{} {}", if existed { "Changed" } else { "Created" }, file_name(path))
}

/// The sentence for a change with no saved copy, from the call's own one-line summary.
pub fn title(tool: &str, summary: &str) -> String {
    let what = summary.trim();
    let with = |lead: &str, alone: &str| if what.is_empty() { alone.to_string() } else { format!("{lead} {what}") };
    match tool {
        // How to undo these is gone, and what named them with it.
        "write_file" | "edit_file" | "create_document" | "create_slides" => "Created or changed a file".into(),
        "remember" => "Saved a memory".into(),
        "task_add" | "task_update" => "Added or changed a task".into(),
        "schedule_add" | "schedule_remove" | "save_automation" => "Set up or removed a reminder".into(),
        "save_skill" => "Saved a skill".into(),
        "update_persona" => "Changed the main bot's character or tone".into(),
        "propose_team_bot" => with("Added teammate", "Added a teammate"),
        "save_meeting_notes" => "Saved meeting notes".into(),
        "work_split" => with("Split up the work:", "Split up the work"),
        "work_message" => with("Told a helper:", "Told a helper something"),
        "work_stop" => with("Stopped a helper:", "Stopped a helper"),
        "create_artifact" => with("Made", "Made an artifact"),
        "update_artifact" => with("Changed the artifact", "Changed an artifact"),
        crate::own_settings::TOOL => with("Changed Heron's settings:", "Changed Heron's settings"),
        "forget" => "Forgot a memory".into(),
        "draft_email" => with("Drafted an email:", "Drafted an email"),
        "shell" | "vm_exec" => with("Ran", "Ran a command"),
        crate::computers::TOOL => with("On another computer:", "Worked on another computer"),
        "dev_server" => with("Project server:", "Started or stopped the project's server"),
        "browser_click" => with("Clicked on a website:", "Clicked on a website"),
        "browser_type" => with("Typed on a website:", "Typed on a website"),
        "browser_fill_login" => "Signed in on a website".into(),
        t if t.starts_with("browser_") => with("On a website:", "Used a website"),
        t if t.starts_with("computer_") => with("In another app:", "Used another app"),
        t if t.starts_with("microsoft_") => with("In your Microsoft apps:", "Used your Microsoft apps"),
        t if t.starts_with("phone_") => with("On your iPhone:", "Used your iPhone"),
        t => match connected_app(t) {
            Some((app, action)) => format!("{}: {}", app_name(&app), action.replace(['_', '-'], " ")),
            None => with(&format!("{}:", t.replace('_', " ")), &t.replace('_', " ")),
        },
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_sent_message_says_it_was_sent_and_a_draft_does_not() {
        assert_eq!(cannot("mcp__gmail__send_email", true), "Already sent. Heron can't unsend it.");
        assert_eq!(cannot("mcp__gmail__create_draft_reply", true), "This was done in Gmail, so it can only be reversed there.");
        assert!(cannot("draft_email", true).contains("didn't send it"));
        assert_eq!(title("mcp__gmail__send_email", ""), "Gmail: send email");
    }

    #[test]
    fn a_message_that_was_refused_is_not_called_sent() {
        for tool in ["mcp__gmail__send_email", "mcp__gmail__archive"] {
            assert_eq!(cannot(tool, false), "This did not finish. Look in Gmail to see what was done.");
        }
    }

    #[test]
    fn only_a_message_action_gets_a_sent_receipt() {
        for action in ["list_senders", "get_reply", "forwarding_rules", "delete_scheduled_send", "prepare_send", "unpublish", "draft_reply"] {
            let note = cannot(&format!("mcp__mail__{action}"), true);
            assert!(!note.contains("Already sent"), "{action}");
        }
        for action in ["send_email", "send_message", "reply", "forward_email", "post_message"] {
            assert!(cannot(&format!("mcp__mail__{action}"), true).starts_with("Already sent."), "{action}");
        }
    }

    #[test]
    fn an_app_named_send_does_not_turn_a_list_into_a_sent_message() {
        let wire = crate::mcp::mcp_wire_name("sample__send", "list_items");
        crate::mcp::remember_mcp_tool("sample__send", "list_items", &wire);
        assert!(!cannot(&wire, true).contains("Already sent"));
        assert!(title(&wire, "").ends_with(": list items"));
        assert!(!cannot("mcp__unregistered__send__list_items", true).contains("Already sent"));
    }

    #[test]
    fn every_tool_that_changes_something_has_a_reason_or_a_record() {
        for tool in crate::tools::ToolRegistry::builtin().names() {
            if !always_recorded(&tool) {
                assert!(!cannot(&tool, true).is_empty(), "{tool}");
            }
            assert!(!title(&tool, "x").is_empty(), "{tool}");
        }
    }
}

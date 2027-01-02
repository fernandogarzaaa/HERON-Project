import Foundation

/// What the office says about an agent.
public enum OfficeWords {
    /// The small line above a name. A free agent has its title there, if it earned one.
    public static func tag(_ a: OfficeNow.Agent) -> String {
        switch a.state {
        case .waiting: wants(a)
        case .working: busy(a.tool, a.detail)
        case .thinking: "Thinking…"
        case .talking: a.voice == .speaking ? "Speaking" : "Writing a reply"
        case .done: "Done"
        case .error: "Stopped by a problem"
        case .listening: a.voice == .listening ? "Listening to you" : ""
        case .idle: a.rank?.title ?? ""
        }
    }

    /// What an agent is known for, on its card.
    public static func known(_ rank: OfficeNow.Rank?) -> String {
        guard let r = rank else { return "New here. The first finished job brings a first level." }
        return "\(r.title). Level \(r.level) at \(r.kindName.lowercased()), with \(r.jobs) finished. \(max(1, r.next - r.jobs)) more to level \(r.level + 1)."
    }

    public static let manners: [(id: String, name: String)] = [("cheerful", "Cheerful"), ("dry", "Dry"), ("calm", "Calm"), ("curious", "Curious"), ("careful", "Careful")]

    /// The sentence on an agent's card.
    public static func sentence(_ a: OfficeNow.Agent) -> String {
        let what: String = switch a.state {
        case .waiting: wants(a) + "."
        case .working: busy(a.tool, a.detail) + "."
        case .thinking: "Thinking."
        case .talking: a.voice == .speaking ? "Speaking." : "Writing a reply."
        case .listening: a.voice == .listening ? "Listening to you." : "With the team, waiting for their turn."
        case .done: "Just finished."
        case .error: "Stopped by a problem. The chat says what happened."
        case .idle: "Free right now."
        }
        return a.outside && a.state != .idle ? what + " Has read content from outside, so check what it asks for." : what
    }

    public static func wants(_ a: OfficeNow.Agent) -> String {
        switch a.tool {
        case nil, "": "Has a question for you"
        case "write_file", "create_document", "create_slides": "Wants to write a file"
        case "edit_file": "Wants to edit a file"
        case "create_artifact": "Wants to make something for you"
        case "update_artifact": "Wants to change an artifact"
        case "shell", "run_command": "Wants to run a command"
        case "read_file", "list_dir", "search_files", "find_files": "Wants to read outside your folder"
        case "web_search", "web_fetch", "fetch_url": "Wants to look something up"
        case "send_email": "Wants to send an email"
        case "draft_email": "Wants to open an email draft"
        default: "Needs your OK"
        }
    }

    public static func busy(_ tool: String?, _ detail: String?) -> String {
        guard let tool, !tool.isEmpty else { return "Working" }
        if tool.hasPrefix("browser_") { return "In the browser" }
        let verb: String
        switch tool {
        case "read_file": verb = "Reading"
        case "write_file", "create_document": verb = "Writing"
        case "edit_file": verb = "Editing"
        case "list_dir": verb = "Looking in"
        case "shell", "run_command": return "Running a command"
        case "create_slides": return "Making slides"
        case "create_artifact": return "Making something for you"
        case "update_artifact": return "Changing an artifact"
        case "read_artifact", "list_artifacts": return "Looking at the artifacts"
        case "search_files": return "Searching files"
        case "find_files": return "Looking for files"
        case "web_fetch", "fetch_url": return "Reading a web page"
        case "web_search": return "Searching the web"
        case "remember": return "Making a note"
        case "recall": return "Checking memory"
        case "read_project": return "Looking through the project"
        case "delegate": return "Working with a helper"
        case "schedule_add": return "Setting a reminder"
        case "use_skill": return "Using a skill"
        default:
            let plain = tool.hasPrefix("mcp__") ? String(tool.dropFirst(5)) : tool
            return "Using " + plain.replacingOccurrences(of: "__", with: " → ")
        }
        let file = (detail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: { $0 == "/" || $0 == "\\" }).last
        guard let file, !file.isEmpty else { return verb == "Looking in" ? "Looking in a folder" : verb + " a file" }
        return "\(verb) \(file)"
    }
}

import HeronCore

/// What a step that waits in the Inbox says about where it came from: a job by its name, a conversation by its title.
enum ParkedCopy {
    static func from(_ item: ParkedApproval) -> String {
        guard let chat = item.chat else { return "From “\(item.origin)”" }
        return chat.isEmpty ? "From a chat" : "From the chat “\(chat)”"
    }

    static func why(_ item: ParkedApproval) -> String {
        let time = Fmt.time(item.timestamp)
        guard let chat = item.chat else {
            return "This step needed your approval at \(time) during “\(item.origin)”. Nobody was here to answer, so the run skipped this step and carried on."
        }
        return "This step needed your approval at \(time) in \(chat.isEmpty ? "a chat" : "the chat “\(chat)”"). Nobody answered in time, so the reply went on without it."
    }

    static func openTitle(_ item: ParkedApproval) -> String {
        let name = item.chat ?? item.origin
        return name.isEmpty ? "Open the chat" : "Open “\(name)”"
    }

    static func footer(_ item: ParkedApproval) -> String {
        if item.alwaysText != nil { return "Approving runs this one step now. “Always allow” also stops Heron from asking next time." }
        return item.chat == nil ? "Approving runs this one step now, with the job's permissions. It doesn't change what the job may do next time."
            : "Approving runs this one step now. Heron asks again next time."
    }
}

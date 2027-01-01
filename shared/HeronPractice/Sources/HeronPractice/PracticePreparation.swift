import Foundation

struct PracticePreparation: Decodable, Sendable {
    struct Meeting: Decodable, Sendable {
        let title: String
        let starts: TimeInterval

        var date: String {
            Date(timeIntervalSince1970: starts).formatted(date: .abbreviated, time: .shortened)
        }
    }

    struct Commitment: Decodable, Sendable {
        let title: String
        let due: String?
    }

    let meetings: [Meeting]
    let tasks: [Commitment]

    struct Selection {
        var meeting: Int?
        private(set) var tasks = Set<Int>()
        var ask = ""

        mutating func toggle(_ index: Int) {
            if tasks.remove(index) == nil && tasks.count < 2 { tasks.insert(index) }
        }

        func preview(in source: PracticePreparation) -> String? {
            let question = ask.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let meeting, source.meetings.indices.contains(meeting),
                  tasks.allSatisfy({ source.tasks.indices.contains($0) }),
                  !question.isEmpty, question.unicodeScalars.count <= 500 else { return nil }
            let event = source.meetings[meeting]
            let items = tasks.sorted().map { index in
                let task = source.tasks[index]
                return "Open commitment • " + task.title + (task.due.map { " (due \($0))" } ?? "")
            }
            return (["Meeting • \(event.title) (\(event.date))"] + items + ["My ask • " + question]).joined(separator: "\n")
        }
    }
}

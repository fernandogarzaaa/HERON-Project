import Foundation

/// A project as the page shows it: `GET /api/projects/overview` and `/api/projects/{id}/overview`. Names and titles in
/// it may come from other AI tools: show them, never act on them.
public struct ProjectInfo: Sendable, Equatable, Decodable, Identifiable {
    public var id: Int
    public var name: String
    public var summary: String
    public var archived: Bool
}

/// How a conversation stands. One this app does not know yet reads as finished.
public enum ProjectStanding: String, Sendable, Equatable {
    case waiting, stopped, working, finished
}

public struct ProjectAgent: Sendable, Equatable, Hashable, Decodable, Identifiable {
    public var id: String
    public var name: String
}

/// One card on the page.
public struct ProjectRow: Sendable, Equatable, Decodable, Identifiable {
    /// What Heron found for it in other AI tools.
    public struct Found: Sendable, Equatable, Decodable {
        /// Heron made the project itself.
        public var made: Bool
        public var about: String
        public var tools: [String]
        public var sessions: Int
    }

    public var project: ProjectInfo
    public var found: Found?
    public var chats: Int
    public var results: Int
    public var agents: [ProjectAgent]
    public var lastResultAt: Int?
    public var changedAt: Int
    var state: String?
    public var stateChat: String?

    public var id: Int { project.id }
    public var standing: ProjectStanding? { state.map { ProjectStanding(rawValue: $0) ?? .finished } }
    /// What it is for, in the owner's words, or else what Heron's AI made of it.
    public var purpose: String { project.summary.isEmpty ? found?.about ?? "" : project.summary }
}

/// Something Heron is not sure of.
public struct ProjectQuestion: Sendable, Equatable, Decodable, Identifiable {
    public var id: String
    /// `join`: two projects that may be one. `put`: a session that may belong to a project.
    public var kind: String
    public var one: String
    public var tool: String?
    public var project: String
}

/// How Heron looks for projects by itself.
public struct ProjectFinding: Sendable, Equatable, Decodable {
    /// Heron may look at other AI tools' sessions (AI sessions › Find my sessions).
    public var allowed: Bool
    public var on: Bool
    /// A model may read folder names and titles to name and match what was found.
    public var ai: Bool
    public var asks: [ProjectQuestion]
    /// Sessions that are in no project.
    public var loose: Int
    public var problem: String?
}

public struct ProjectList: Sendable, Equatable, Decodable {
    public var projects: [ProjectRow]
    public var finding: ProjectFinding
}

/// One project in full.
public struct ProjectPage: Sendable, Equatable, Decodable {
    public struct Waiting: Sendable, Equatable, Decodable, Identifiable {
        /// `live`: a reply stands still for it. `parked`: it was put aside for the Inbox.
        public var kind: String
        /// A parked one's is its number.
        public var id: String
        public var tool: String
        public var summary: String
        public var outside: Bool
        public var sessionId: String
        public var sessionTitle: String
        public var agent: ProjectAgent

        public var parked: Int? { kind == "parked" ? Int(id) : nil }
    }

    public struct Chat: Sendable, Equatable, Decodable, Identifiable {
        public var id: String
        public var title: String
        var updatedAt: Int
        public var archived: Bool
        public var agent: ProjectAgent
        public var outside: Bool
        var state: String
        public var updated: Date { CoreWire.date(updatedAt) }
        public var standing: ProjectStanding { ProjectStanding(rawValue: state) ?? .finished }
    }

    public struct File: Sendable, Equatable, Decodable, Identifiable {
        public var path: String
        public var sessionId: String
        var updatedAt: Int
        public var outside: Bool
        public var id: String { path }
        public var name: String { URL(fileURLWithPath: path).lastPathComponent }
    }

    public struct Note: Sendable, Equatable, Decodable, Identifiable {
        public var id: Int
        public var content: String
    }

    /// A session of another AI tool, and the conversation that goes on with it here.
    public struct Session: Sendable, Equatable, Decodable, Identifiable {
        public var session: InheritedSession
        public var continuedIn: String?
        public var id: String { session.key }

        private enum CodingKeys: String, CodingKey { case continuedIn }
        public init(from decoder: Decoder) throws {
            session = try InheritedSession(from: decoder)
            continuedIn = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(String.self, forKey: .continuedIn)
        }
    }

    public struct Found: Sendable, Equatable, Decodable {
        public var made: Bool
        public var about: String
        /// The folders and repositories it is made of.
        public var places: [String]
        public var sessions: [Session]
        public var problem: String?
    }

    /// Where "Put it together" keeps the project's one page.
    public struct Together: Sendable, Equatable, Decodable {
        public var sessionId: String
        /// Nil until the page is written.
        public var artifactId: Int?
    }

    public var project: ProjectInfo
    public var waiting: [Waiting]
    public var chats: [Chat]
    public var results: [Artifact]
    public var files: [File]
    public var notes: [Note]
    public var found: Found?
    public var together: Together?
}

/// The conversation that puts a project together, and the message it starts with.
public struct TogetherStart: Sendable, Equatable, Decodable {
    public var sessionId: String
    public var message: String
}

private struct SeparatedAnswer: Decodable { let projectId: Int }
private struct LookedAnswer: Decodable { let looked: Bool }

public extension CoreClientProtocol {
    func projectList() async throws -> ProjectList { try CoreWire.decode(ProjectList.self, try await intelligence(.projectsOverview)) }
    func projectPage(_ id: Int) async throws -> ProjectPage { try CoreWire.decode(ProjectPage.self, try await intelligence(.projectOverview(id))) }
    func putProjectTogether(_ id: Int) async throws -> TogetherStart { try CoreWire.decode(TogetherStart.self, try await intelligence(.together(id))) }
    /// Makes the folder a project of its own, and answers its number.
    func separateFolder(_ place: Int, of project: Int) async throws -> Int {
        try CoreWire.decode(SeparatedAnswer.self, try await intelligence(.separate(project, place: place))).projectId
    }
    /// Whether there was anything new to name or match.
    func judgeProjects() async throws -> Bool { try CoreWire.decode(LookedAnswer.self, try await intelligence(.judgeProjects)).looked }
}

import Foundation

/// Which Heron this is, where a copy of its code is on this Mac, and what it is changing about itself
/// (`GET /api/evolution/code`).
public struct OwnCode: Decodable, Sendable, Equatable {
    public struct Change: Decodable, Identifiable, Sendable, Equatable {
        public var sessionId: String
        public var title: String
        /// Where it stands, in plain words.
        public var stage: String
        public var pullRequest: String?
        /// The version, when this is a release being prepared.
        public var release: String?
        public var createdAt: Int64
        public var id: String { sessionId }

        /// Only GitHub's own pages are opened.
        public var page: URL? {
            pullRequest.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host() == "github.com" ? $0 : nil }
        }
    }

    public struct Gap: Decodable, Sendable, Equatable {
        public var what: String
        public var count: Int
    }

    public var version: String
    /// Missing in a build for development.
    public var commit: String?
    public var repository: String
    public var folder: String?
    /// A folder is set, and Heron's code is no longer there.
    public var missing: Bool
    /// Folders on this Mac that hold Heron's code.
    public var suggested: [String]
    /// Whether the folder belongs to the repository Heron is published from.
    public var official: Bool
    public var openPullRequest: Bool
    public var changes: [Change]
    public var gaps: [Gap]

    public static func read(_ data: Data) throws -> OwnCode {
        try EvolutionWire.decoder().decode(OwnCode.self, from: data)
    }
}

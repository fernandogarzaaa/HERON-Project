import Foundation

public struct PullEvidence: Decodable, Equatable, Sendable {
    public struct File: Decodable, Equatable, Sendable {
        public let path: String
        public let sha: String
        public let status: String
        public let previousPath: String?
        public let patchHash: String?
    }

    public struct Check: Decodable, Equatable, Sendable {
        public enum State: String, Decodable, Sendable, CaseIterable {
            case passed, skipped, pending, failed, cancelled, unknown
        }

        public let name: String
        public let state: State
        public let head: String
        let runId: UInt64?
    }

    public let url: String
    public let head: String
    public let base: String
    public let expectedFiles: Int?
    public let filesComplete: Bool
    public let files: [File]
    public let expectedChecks: Int?
    public let checksComplete: Bool
    public let checks: [Check]

    public var currentChecks: [Check] {
        if hasFullChecks { return checks }
        return checks.filter { $0.head == head && $0.state != .passed }
    }

    public var hasFullChecks: Bool {
        let ids = checks.compactMap(\.runId)
        return checksComplete && !checks.isEmpty && checks.count == expectedChecks &&
            !ids.contains(0) && Set(ids).count == checks.count &&
            checks.allSatisfy { $0.head == head && !$0.name.isEmpty } && Set(checks.map(\.name)).count == checks.count
    }

    public var hasFullFileList: Bool {
        filesComplete && !files.isEmpty && files.count == expectedFiles &&
            Set(files.map(\.path)).count == files.count &&
            files.allSatisfy { file in
                guard !file.path.isEmpty, !file.status.isEmpty, Self.validObject(file.sha) else { return false }
                guard let hash = file.patchHash else { return true }
                return hash.utf8.count == 64 && Self.validObject(hash)
            }
    }

    public static func validObject(_ value: String) -> Bool {
        [40, 64].contains(value.utf8.count) && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            && value.contains(where: { $0 != "0" })
    }
}

public struct RepositoryEvidence: Decodable, Equatable, Sendable {
    public let localHead: String?
    public let pull: PullEvidence?
}

public extension CoreClientProtocol {
    func repositoryEvidence(session: String) async throws -> RepositoryEvidence {
        guard !session.isEmpty else { throw CoreError.failed("No session is linked to this run.") }
        let evidence = try CoreWire.decode(RepositoryEvidence.self, try await copies(.evidence(id: session)))
        if let local = evidence.localHead, !PullEvidence.validObject(local) {
            throw CoreError.failed("Invalid local commit.")
        }
        if let pull = evidence.pull {
            guard !pull.url.isEmpty, PullEvidence.validObject(pull.head), PullEvidence.validObject(pull.base) else {
                throw CoreError.failed("Missing pull request or commit identity.")
            }
        }
        return evidence
    }
}

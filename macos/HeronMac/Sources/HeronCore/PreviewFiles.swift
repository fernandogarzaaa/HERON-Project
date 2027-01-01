import Foundation

/// The preview core's folders, answered as the core answers them.
final class PreviewFiles: @unchecked Sendable {
    private let lock = NSLock()
    private var state = FileFolders(folders: [], model: "claude-sonnet")
    private var library = PreviewLibrary()
    private var seen: [FilesRequest] = []

    /// Every request so far, in order (test hook).
    var requests: [FilesRequest] { lock.withLock { seen } }

    func answer(_ request: FilesRequest) throws -> Data {
        try lock.withLock {
            if case .cloud = request { throw CloudFilesIssue.registration }
            seen.append(request)
            var folders = state.folders
            // A reading is over by the time anyone asks again.
            var reading: ReadingProgress?
            switch request {
            case let .library(operation): return try library.answer(operation, folders: state)
            case .cloud: throw CloudFilesIssue.registration
            case .list, .refresh: break
            case .add(let path):
                guard path != "/" else { throw CoreError.failed("That is too much at once. Pick a folder inside it, such as Documents.") }
                if !folders.contains(where: { $0.path == path }) {
                    folders.append(FileFolder(path: path, name: path.split(separator: "/").last.map(String.init) ?? path, files: 12, leftOut: 1))
                    reading = ReadingProgress(done: 4, total: 13)
                }
            case .remove(let path):
                guard folders.contains(where: { $0.path == path }) else { throw CoreError.failed("Heron isn't using that folder.") }
                folders.removeAll { $0.path == path }
            case .citation: return Data(#"{"status":"unavailable"}"#.utf8)
            case let .reveal(_, mark):
                guard mark > 0 else { throw CoreError.failed("That file has moved or is no longer one Heron uses.") }
                return Data("{}".utf8)
            }
            let leftOut = folders.map { LeftOutFile(folder: $0.path, name: "passwords.txt", why: "Its name says it holds passwords or keys") }
            state = FileFolders(folders: folders, leftOutFiles: leftOut, model: state.model)
            var shown = state
            shown.reading = reading
            let encoder = JSONEncoder()
            encoder.keyEncodingStrategy = .convertToSnakeCase
            return try encoder.encode(shown)
        }
    }
}

extension PreviewCoreClient {
    public func files(_ request: FilesRequest) async throws -> Data { try filesState.answer(request) }

    /// Every files request so far, in order (test hook).
    public var filesRequests: [FilesRequest] { filesState.requests }
}

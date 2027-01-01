import Foundation

/// The owner's own files: the folders Heron answers from, and the passages behind a reply (`/api/files`).
public enum FilesRequest: Sendable, Equatable {
    case list
    case add(path: String)
    case remove(path: String)
    /// Look for files that are new or changed.
    case refresh
    /// Show a source in the Finder. It names the source by its mark, so nothing but a passage Heron used can be shown.
    case reveal(session: String, mark: Int)
    case citation(session: String, mark: Int)
    case cloud(CloudFilesRequest)
    case library(LibraryRequest)

    var wire: (method: String, path: String, body: [String: Any]?) {
        switch self {
        case .list: return ("GET", "/files", nil)
        case .add(let path): return ("POST", "/files/folders", ["path": path])
        case .remove(let path): return ("POST", "/files/folders/remove", ["path": path])
        case .refresh: return ("POST", "/files/refresh", [:])
        case let .reveal(session, mark): return ("POST", "/files/reveal", ["session_id": session, "mark": mark])
        case let .citation(session, mark): return ("POST", "/files/citation", ["session_id": session, "mark": mark])
        case let .cloud(request): return ("POST", "/files/cloud", request.body)
        case let .library(request): return request.wire
        }
    }
}

public extension CoreClientProtocol {
    /// Every request but `reveal` answers with the folders as they are now.
    func fileFolders(_ request: FilesRequest) async throws -> FileFolders {
        try CoreWire.decoder().decode(FileFolders.self, from: try await files(request))
    }
}

public struct FileFolder: Codable, Sendable, Equatable, Identifiable {
    public var path: String
    public var name: String
    public var files: Int
    public var leftOut: Int
    /// False while the folder can't be opened, such as one on a disk that isn't connected.
    public var found: Bool
    public var incomplete: Bool?
    public var id: String { path }

    public init(path: String, name: String, files: Int, leftOut: Int = 0, found: Bool = true, incomplete: Bool? = nil) {
        self.path = path
        self.name = name
        self.files = files
        self.leftOut = leftOut
        self.found = found
        self.incomplete = incomplete
    }
}

/// A file Heron does not answer from, and why.
public struct LeftOutFile: Codable, Sendable, Equatable, Identifiable {
    public var folder: String
    public var name: String
    public var why: String
    public var id: String { folder + "/" + name }

    public init(folder: String, name: String, why: String) {
        self.folder = folder
        self.name = name
        self.why = why
    }
}

public struct ReadingProgress: Codable, Sendable, Equatable {
    public var done: Int
    public var total: Int

    public init(done: Int, total: Int) {
        self.done = done
        self.total = total
    }
}

/// `GET /api/files`.
public struct FileFolders: Codable, Sendable, Equatable {
    public var folders: [FileFolder]
    public var files: Int
    public var leftOut: Int
    /// The first ones only; `leftOut` is the full count.
    public var leftOutFiles: [LeftOutFile]
    /// Nil when nothing is being read.
    public var reading: ReadingProgress?
    public var model: String
    public var modelIsLocal: Bool

    public init(folders: [FileFolder], leftOutFiles: [LeftOutFile] = [], reading: ReadingProgress? = nil, model: String, modelIsLocal: Bool = false) {
        self.folders = folders
        files = folders.reduce(0) { $0 + $1.files }
        leftOut = folders.reduce(0) { $0 + $1.leftOut }
        self.leftOutFiles = leftOutFiles
        self.reading = reading
        self.model = model
        self.modelIsLocal = modelIsLocal
    }
}

/// A passage a reply was taken from.
public struct FileSource: Codable, Sendable, Equatable, Identifiable {
    /// The `[1]` in the reply.
    public var number: Int
    /// What the core knows it by in this conversation.
    public var mark: Int
    /// The file's path inside its folder.
    public var name: String
    /// "page 3". Empty for a format without such places.
    public var place: String
    public var heading: String
    /// Empty once its folder was removed.
    public var quote: String
    public var path: String
    public var id: Int { number }

    public init(number: Int, mark: Int, name: String, place: String = "", heading: String = "", quote: String, path: String) {
        self.number = number
        self.mark = mark
        self.name = name
        self.place = place
        self.heading = heading
        self.quote = quote
        self.path = path
    }

    public var fileName: String { name.split(separator: "/").last.map(String.init) ?? name }

    /// "Lease.pdf, page 3". A Word file has no fixed pages, so its heading says where to look.
    public var label: String {
        if !place.isEmpty { return "\(fileName), \(place)" }
        return heading.isEmpty ? fileName : "\(fileName), “\(heading)”"
    }

    static func list(_ json: Any?) -> [FileSource] {
        guard let json, let data = try? JSONSerialization.data(withJSONObject: json) else { return [] }
        return (try? CoreWire.decode([FileSource].self, data)) ?? []
    }

    /// The same text and sources with every number raised, for a reply that follows another in one message.
    static func shifted(_ text: String, _ sources: [FileSource], by offset: Int) -> (String, [FileSource]) {
        guard offset > 0, !sources.isEmpty else { return (text, sources) }
        var text = text
        // From the last number down, so a raised one is not raised again.
        for source in sources.sorted(by: { $0.number > $1.number }) {
            text = text.replacingOccurrences(of: "[\(source.number)]", with: "[\(source.number + offset)]")
        }
        return (text, sources.map { var s = $0; s.number += offset; return s })
    }
}

/// While a reply is being written, Heron marks what it takes from the owner's files with marks such as `[f3]`. They become
/// numbers once the reply is complete, and nobody should see or hear them before.
public enum FileMarks {
    private static let whole = #"[ \t]*\[[fF]\d{1,6}(\s*[,;]\s*[fF]?\d{1,6})*\]"#
    private static let begun = #"[ \t]*\[([fF][fF\d,; ]*)?$"#

    /// The text without its marks. `live`: the text is still growing, so a mark that is only half there goes too.
    public static func removed(from text: String, live: Bool = false) -> String {
        guard text.contains("[") else { return text }
        let out = text.replacingOccurrences(of: whole, with: "", options: .regularExpression)
        return live ? out.replacingOccurrences(of: begun, with: "", options: .regularExpression) : out
    }
}
